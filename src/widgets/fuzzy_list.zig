const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const text_input_mod = @import("text_input.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;
const TextInput = text_input_mod.TextInput;

/// Default subtle dark charcoal background for minimalist text inputs (`#1A1A1A`).
pub const DEFAULT_INPUT_BG: StyleColor = StyleColor.fromRgb(0x1A, 0x1A, 0x1A);

/// Default clean accent color for fuzzy-matched characters.
pub const DEFAULT_ACCENT: StyleColor = StyleColor.fromRgb(0x64, 0xB4, 0xFF);

fn isWordBoundary(candidate: []const u8, idx: usize) bool {
    if (idx == 0) return true;
    const prev = candidate[idx - 1];
    const curr = candidate[idx];
    if (prev == ' ' or prev == '_' or prev == '-' or prev == '/' or prev == '.' or prev == ':' or prev == '\\') {
        return true;
    }
    // camelCase boundary
    if (std.ascii.isLower(prev) and std.ascii.isUpper(curr)) {
        return true;
    }
    return false;
}

const MatchResult = struct {
    score: i32,
    count: usize,
};

fn evaluateFromStart(
    query: []const u8,
    candidate: []const u8,
    first_pos: usize,
    out_buf: ?[]usize,
) ?MatchResult {
    var score: i32 = 0;
    var qi: usize = 0;
    var ci: usize = first_pos;
    var prev_match: ?usize = null;
    var consecutive: i32 = 0;
    var written: usize = 0;

    while (qi < query.len) : (qi += 1) {
        const q_ch = query[qi];
        const q_low = std.ascii.toLower(q_ch);

        var found: ?usize = null;
        if (qi == 0) {
            found = first_pos;
        } else {
            var scan = ci;
            while (scan < candidate.len) : (scan += 1) {
                if (std.ascii.toLower(candidate[scan]) == q_low) {
                    found = scan;
                    break;
                }
            }
        }

        const pos = found orelse return null;

        // Base match score
        score += 16;

        // Exact case bonus
        if (candidate[pos] == q_ch) {
            score += 2;
        }

        // Start-of-string / word-boundary bonuses
        if (pos == 0) {
            score += 24;
        } else if (isWordBoundary(candidate, pos)) {
            score += 14;
        }

        // Consecutive match bonus vs gap penalty
        if (prev_match) |pm| {
            if (pos == pm + 1) {
                consecutive += 1;
                score += 12 + consecutive * 4;
            } else {
                consecutive = 0;
                const gap: i32 = @intCast(@min(pos - pm - 1, 1000));
                score -= gap * 2;
            }
        }

        if (out_buf) |buf| {
            if (written < buf.len) {
                buf[written] = pos;
                written += 1;
            }
        }

        prev_match = pos;
        ci = pos + 1;
    }

    // Prefer shorter candidates (exact matches rank highest)
    const extra_len: i32 = @intCast(@min(candidate.len - query.len, 10000));
    score -= extra_len;

    return .{ .score = score, .count = written };
}

/// Pure case-insensitive subsequence fuzzy matcher.
/// Returns `null` if `query` is not a subsequence of `candidate`.
/// Rewards consecutive matches, start-of-string and word-boundary matches, and shorter candidates.
pub fn fuzzyScore(query: []const u8, candidate: []const u8) ?i32 {
    if (query.len == 0) return 0;
    if (query.len > candidate.len) return null;

    const first_low = std.ascii.toLower(query[0]);
    var best: ?i32 = null;

    for (candidate, 0..) |ch, i| {
        if (candidate.len - i < query.len) break;
        if (std.ascii.toLower(ch) != first_low) continue;
        if (evaluateFromStart(query, candidate, i, null)) |res| {
            if (best == null or res.score > best.?) {
                best = res.score;
            }
        }
    }
    return best;
}

/// Compute matched byte indices for `query` within `candidate`, writing into `out_buf`
/// and returning the populated sub-slice. Returns an empty slice on empty query or no match.
pub fn matchIndices(query: []const u8, candidate: []const u8, out_buf: []usize) []usize {
    if (query.len == 0 or query.len > candidate.len or out_buf.len == 0) {
        return out_buf[0..0];
    }

    const first_low = std.ascii.toLower(query[0]);
    var best_score: ?i32 = null;
    var best_start: usize = 0;

    for (candidate, 0..) |ch, i| {
        if (candidate.len - i < query.len) break;
        if (std.ascii.toLower(ch) != first_low) continue;
        if (evaluateFromStart(query, candidate, i, null)) |res| {
            if (best_score == null or res.score > best_score.?) {
                best_score = res.score;
                best_start = i;
            }
        }
    }

    if (best_score == null) return out_buf[0..0];
    const final = evaluateFromStart(query, candidate, best_start, out_buf) orelse return out_buf[0..0];
    return out_buf[0..final.count];
}

/// Filterable, keyboard-navigable list pairing a `TextInput` query bar with
/// fuzzy-ranked items and accent-highlighted match characters.
pub const FuzzyList = struct {
    pub const FilteredItem = struct {
        index: usize,
        score: i32,
    };

    pub const Options = struct {
        placeholder: []const u8 = "Type to filter...",
        focused: bool = true,
        page_size: usize = 10,
        prefix_selected: []const u8 = "› ",
        prefix_normal: []const u8 = "  ",
        empty_text: []const u8 = "No matches",
        item_style: Style = .{},
        selected_style: Style = .{ .bold = true },
        hover_style: Style = .{},
        match_style: Style = .{ .fg = DEFAULT_ACCENT, .bold = true },
        empty_style: Style = .{ .dim = true },
        input_style: Style = .{ .bg = DEFAULT_INPUT_BG },
        input_focused_style: Style = .{ .bg = DEFAULT_INPUT_BG },
        input_placeholder_style: Style = .{ .bg = DEFAULT_INPUT_BG, .dim = true },
    };

    pub const Action = union(enum) {
        none,
        query_changed,
        selection_changed: usize,
        selected: usize,
    };

    allocator: Allocator,
    items: []const []const u8,
    input: TextInput,
    filtered: std.ArrayListUnmanaged(FilteredItem) = .empty,
    selected: usize = 0,
    hovered: ?usize = null,
    scroll_offset: usize = 0,
    page_size: usize = 10,
    focused: bool = true,
    prefix_selected: []const u8 = "› ",
    prefix_normal: []const u8 = "  ",
    empty_text: []const u8 = "No matches",
    item_style: Style = .{},
    selected_style: Style = .{ .bold = true },
    hover_style: Style = .{},
    match_style: Style = .{ .fg = DEFAULT_ACCENT, .bold = true },
    empty_style: Style = .{ .dim = true },

    pub fn init(allocator: Allocator, items: []const []const u8, opts: Options) !FuzzyList {
        var self = FuzzyList{
            .allocator = allocator,
            .items = items,
            .input = TextInput.init(allocator, .{
                .placeholder = opts.placeholder,
                .focused = opts.focused,
                .style = opts.input_style,
                .focused_style = opts.input_focused_style,
                .placeholder_style = opts.input_placeholder_style,
            }),
            .page_size = @max(opts.page_size, 1),
            .focused = opts.focused,
            .prefix_selected = opts.prefix_selected,
            .prefix_normal = opts.prefix_normal,
            .empty_text = opts.empty_text,
            .item_style = opts.item_style,
            .selected_style = opts.selected_style,
            .hover_style = opts.hover_style,
            .match_style = opts.match_style,
            .empty_style = opts.empty_style,
        };
        errdefer self.deinit();
        try self.refilter();
        return self;
    }

    pub fn deinit(self: *FuzzyList) void {
        self.input.deinit();
        self.filtered.deinit(self.allocator);
    }

    /// Pointer used in `HitMap` / `widget_positions` for the query `TextInput`.
    pub fn inputPtr(self: *const FuzzyList) *anyopaque {
        return @constCast(@ptrCast(&self.input));
    }

    /// Pointer used in `HitMap` / `widget_positions` for the filtered list region.
    pub fn listPtr(self: *const FuzzyList) *anyopaque {
        return @constCast(@ptrCast(&self.filtered));
    }

    pub fn query(self: *const FuzzyList) []const u8 {
        return self.input.text();
    }

    pub fn setQuery(self: *FuzzyList, value: []const u8) !void {
        try self.input.setText(value);
        try self.refilter();
        self.selected = 0;
        self.scroll_offset = 0;
        self.hovered = null;
    }

    pub fn clearQuery(self: *FuzzyList) !void {
        self.input.clear();
        try self.refilter();
        self.selected = 0;
        self.scroll_offset = 0;
        self.hovered = null;
    }

    pub fn setItems(self: *FuzzyList, items: []const []const u8) !void {
        self.items = items;
        try self.refilter();
    }

    pub fn setFocused(self: *FuzzyList, focused: bool) void {
        self.focused = focused;
        self.input.focused = focused;
    }

    pub fn filteredCount(self: *const FuzzyList) usize {
        return self.filtered.items.len;
    }

    /// Original index into `self.items` for the currently selected filtered row.
    pub fn selectedOriginalIndex(self: *const FuzzyList) ?usize {
        if (self.filtered.items.len == 0 or self.selected >= self.filtered.items.len) return null;
        return self.filtered.items[self.selected].index;
    }

    pub fn selectedItem(self: *const FuzzyList) ?[]const u8 {
        const orig = self.selectedOriginalIndex() orelse return null;
        return self.items[orig];
    }

    /// Recompute filtered and score-sorted item indices from the current query.
    pub fn refilter(self: *FuzzyList) !void {
        self.filtered.clearRetainingCapacity();
        const q = self.input.text();

        if (q.len == 0) {
            try self.filtered.ensureTotalCapacity(self.allocator, self.items.len);
            for (0..self.items.len) |i| {
                self.filtered.appendAssumeCapacity(.{ .index = i, .score = 0 });
            }
        } else {
            for (self.items, 0..) |item, i| {
                if (fuzzyScore(q, item)) |s| {
                    try self.filtered.append(self.allocator, .{ .index = i, .score = s });
                }
            }
            std.mem.sort(FilteredItem, self.filtered.items, {}, struct {
                fn lessThan(_: void, a: FilteredItem, b: FilteredItem) bool {
                    if (a.score != b.score) return a.score > b.score;
                    return a.index < b.index;
                }
            }.lessThan);
        }

        if (self.filtered.items.len == 0) {
            self.selected = 0;
            self.scroll_offset = 0;
        } else if (self.selected >= self.filtered.items.len) {
            self.selected = self.filtered.items.len - 1;
        }
        self.hovered = null;
        self.ensureVisible(self.page_size);
    }

    pub fn ensureVisible(self: *FuzzyList, visible_rows: usize) void {
        const count = self.filtered.items.len;
        if (visible_rows == 0 or count == 0) {
            self.scroll_offset = 0;
            return;
        }
        const max_offset = count -| visible_rows;
        if (self.scroll_offset > max_offset) {
            self.scroll_offset = max_offset;
        }
        if (self.selected < self.scroll_offset) {
            self.scroll_offset = self.selected;
        } else if (self.selected >= self.scroll_offset + visible_rows) {
            self.scroll_offset = self.selected - visible_rows + 1;
        }
    }

    pub fn setViewportHeight(self: *FuzzyList, rows: usize) void {
        self.page_size = @max(rows, 1);
        self.ensureVisible(self.page_size);
    }

    /// Handle navigation (`up`/`down`/`page_up`/`page_down`/`enter`) and query editing.
    pub fn handleKey(self: *FuzzyList, key: Key) !Action {
        if (!self.focused) return .none;
        self.input.focused = true;

        switch (key) {
            .up => {
                if (self.filtered.items.len == 0) return .none;
                if (self.selected > 0) {
                    self.selected -= 1;
                    self.hovered = null;
                    self.ensureVisible(self.page_size);
                    return .{ .selection_changed = self.filtered.items[self.selected].index };
                }
                return .none;
            },
            .down => {
                if (self.filtered.items.len == 0) return .none;
                if (self.selected + 1 < self.filtered.items.len) {
                    self.selected += 1;
                    self.hovered = null;
                    self.ensureVisible(self.page_size);
                    return .{ .selection_changed = self.filtered.items[self.selected].index };
                }
                return .none;
            },
            .page_up => {
                if (self.filtered.items.len == 0) return .none;
                const prev = self.selected;
                self.selected -|= self.page_size;
                if (self.selected != prev) {
                    self.hovered = null;
                    self.ensureVisible(self.page_size);
                    return .{ .selection_changed = self.filtered.items[self.selected].index };
                }
                return .none;
            },
            .page_down => {
                if (self.filtered.items.len == 0) return .none;
                const prev = self.selected;
                self.selected = @min(self.selected + self.page_size, self.filtered.items.len - 1);
                if (self.selected != prev) {
                    self.hovered = null;
                    self.ensureVisible(self.page_size);
                    return .{ .selection_changed = self.filtered.items[self.selected].index };
                }
                return .none;
            },
            .enter => {
                if (self.selectedOriginalIndex()) |orig| {
                    return .{ .selected = orig };
                }
                return .none;
            },
            else => {
                const input_action = try self.input.handleKey(key);
                if (input_action == .changed) {
                    try self.refilter();
                    self.selected = 0;
                    self.scroll_offset = 0;
                    return .query_changed;
                }
                return .none;
            },
        }
    }

    pub fn localWidget(self: *const FuzzyList) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
            .renderWithPositionsFn = renderWithPositions,
        };
    }

    pub fn node(self: *const FuzzyList) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const FuzzyList, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const FuzzyList) u16 {
        var max_w: usize = self.input.measureWidth();
        const prefix_w = @max(countCodepoints(self.prefix_selected), countCodepoints(self.prefix_normal));
        for (self.items) |item| {
            max_w = @max(max_w, prefix_w + countCodepoints(item));
        }
        return @intCast(@min(max_w, 65535));
    }

    pub fn measureHeight(self: *const FuzzyList) u16 {
        // 1 row for input + at least 1 row for items/empty state
        const list_rows = @max(self.filtered.items.len, 1);
        return @intCast(@min(1 + list_rows, 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const FuzzyList = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const FuzzyList = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn countCodepoints(str: []const u8) usize {
        var count: usize = 0;
        var i: usize = 0;
        while (i < str.len) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[i]) catch 1;
            i += @min(cp_len, str.len - i);
            count += 1;
        }
        return count;
    }

    fn sliceToCols(str: []const u8, max_cols: usize) struct { slice: []const u8, cols: usize } {
        var bytes: usize = 0;
        var cols: usize = 0;
        while (bytes < str.len and cols < max_cols) {
            const cp_len = std.unicode.utf8ByteSequenceLength(str[bytes]) catch 1;
            if (bytes + cp_len > str.len) break;
            bytes += cp_len;
            cols += 1;
        }
        return .{ .slice = str[0..bytes], .cols = cols };
    }

    fn emitStyled(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        text: []const u8,
        style: Style,
    ) !void {
        if (text.len == 0) return;
        const has_style = !style.isEmpty();
        if (has_style) {
            try commands.append(allocator, .{ .set_style = style });
        }
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) {
            try commands.append(allocator, .reset_attributes);
        }
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const res = try renderWithPositions(ptr, size, allocator);
        allocator.free(res.widget_positions);
        return res.commands;
    }

    fn renderWithPositions(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) !layout.RenderResult {
        const self: *const FuzzyList = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);
        var positions: std.ArrayListUnmanaged(layout.WidgetPosition) = .empty;
        errdefer positions.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return .{
                .commands = try commands.toOwnedSlice(allocator),
                .widget_positions = try positions.toOwnedSlice(allocator),
            };
        }

        // Row 0: Query TextInput with subtle dark charcoal background fill
        const input_rect = Rect{ .x = 0, .y = 0, .w = size.w, .h = 1 };
        try positions.append(allocator, .{
            .widget_ptr = self.inputPtr(),
            .bounds = input_rect,
        });

        const active_input_style = if (self.input.focused and !self.input.focused_style.isEmpty())
            self.input.focused_style
        else
            self.input.style;
        if (active_input_style.bg != null) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
            try commands.append(allocator, .{ .set_style = .{ .bg = active_input_style.bg } });
            const fill = try allocator.alloc(u8, size.w);
            @memset(fill, ' ');
            try commands.append(allocator, .{ .draw_text = .{ .text = fill } });
            try commands.append(allocator, .reset_attributes);
        }

        const input_cmds = try self.input.localWidget().view(.{ .w = size.w, .h = 1 }, allocator);
        defer allocator.free(input_cmds);

        // Defer cursor positioning until after list rows so terminal cursor stays in input
        var cursor_cmd_pos: ?DrawCommand = null;
        var cursor_cmd_show: ?DrawCommand = null;
        for (input_cmds, 0..) |cmd, idx| {
            if (cmd == .show_cursor) {
                cursor_cmd_show = cmd;
                if (idx > 0 and input_cmds[idx - 1] == .move_cursor) {
                    cursor_cmd_pos = input_cmds[idx - 1];
                }
                continue;
            }
            if (cmd == .move_cursor and idx + 1 < input_cmds.len and input_cmds[idx + 1] == .show_cursor) {
                continue;
            }
            try commands.append(allocator, cmd);
        }

        // Rows 1..size.h: Filtered list items
        const list_h: u16 = size.h -| 1;
        if (list_h > 0) {
            const list_rect = Rect{ .x = 0, .y = 1, .w = size.w, .h = list_h };
            try positions.append(allocator, .{
                .widget_ptr = self.listPtr(),
                .bounds = list_rect,
            });

            if (self.filtered.items.len == 0) {
                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 1 } });
                const fit = sliceToCols(self.empty_text, size.w);
                try emitStyled(&commands, allocator, fit.slice, self.empty_style);
            } else {
                const visible_rows: usize = list_h;
                var start: usize = self.scroll_offset;
                const max_start = self.filtered.items.len -| visible_rows;
                if (start > max_start) start = max_start;
                if (self.selected < start) {
                    start = self.selected;
                } else if (self.selected >= start + visible_rows) {
                    start = self.selected - visible_rows + 1;
                }

                const q = self.input.text();
                const end = @min(start + visible_rows, self.filtered.items.len);
                var idx_buf: [256]usize = undefined;

                for (start..end, 0..) |fidx, row| {
                    const orig_idx = self.filtered.items[fidx].index;
                    const item_text = self.items[orig_idx];
                    const is_selected = fidx == self.selected;
                    const is_hovered = if (self.hovered) |h| h == fidx else false;

                    const base_style = if (is_selected)
                        self.selected_style
                    else if (is_hovered)
                        self.hover_style
                    else
                        self.item_style;

                    const prefix = if (is_selected) self.prefix_selected else self.prefix_normal;
                    const y: u16 = @intCast(1 + row);
                    try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });

                    const prefix_fit = sliceToCols(prefix, size.w);
                    try emitStyled(&commands, allocator, prefix_fit.slice, base_style);
                    const rem_cols = @as(usize, size.w) -| prefix_fit.cols;

                    if (rem_cols > 0) {
                        const item_fit = sliceToCols(item_text, rem_cols);
                        const shown = item_fit.slice;
                        const matches = matchIndices(q, shown, &idx_buf);

                        if (matches.len == 0) {
                            try emitStyled(&commands, allocator, shown, base_style);
                        } else {
                            // Emit alternating non-matched and matched runs
                            var byte_pos: usize = 0;
                            var mi: usize = 0;
                            while (byte_pos < shown.len) {
                                if (mi < matches.len and matches[mi] == byte_pos) {
                                    // Gather consecutive matched bytes (UTF-8 safe)
                                    const run_start = byte_pos;
                                    while (mi < matches.len and matches[mi] == byte_pos and byte_pos < shown.len) {
                                        const cp_len = std.unicode.utf8ByteSequenceLength(shown[byte_pos]) catch 1;
                                        byte_pos += @min(cp_len, shown.len - byte_pos);
                                        mi += 1;
                                    }
                                    try emitStyled(&commands, allocator, shown[run_start..byte_pos], self.match_style);
                                } else {
                                    const run_start = byte_pos;
                                    const next_match = if (mi < matches.len) matches[mi] else shown.len;
                                    byte_pos = @min(next_match, shown.len);
                                    try emitStyled(&commands, allocator, shown[run_start..byte_pos], base_style);
                                }
                            }
                        }
                    }
                }
            }
        }

        // Restore input cursor last so terminal cursor sits in the query box
        if (cursor_cmd_pos) |pos_cmd| {
            try commands.append(allocator, pos_cmd);
        }
        if (cursor_cmd_show) |show_cmd| {
            try commands.append(allocator, show_cmd);
        }

        return .{
            .commands = try commands.toOwnedSlice(allocator),
            .widget_positions = try positions.toOwnedSlice(allocator),
        };
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "fuzzyScore matches subsequences case-insensitively and ranks accurately" {
    // Non-match returns null
    try std.testing.expect(fuzzyScore("xyz", "abcdef") == null);
    try std.testing.expect(fuzzyScore("abcd", "abc") == null);

    // Empty query matches with score 0
    try std.testing.expectEqual(@as(?i32, 0), fuzzyScore("", "anything"));

    // Case-insensitive match
    try std.testing.expect(fuzzyScore("QUIT", "quit") != null);

    // Consecutive / start-of-string match beats scattered match
    const s_exact = fuzzyScore("save", "save").?;
    const s_prefix = fuzzyScore("save", "save_file").?;
    const s_boundary = fuzzyScore("save", "auto_save").?;
    const s_scattered = fuzzyScore("save", "s_a_v_e_long_name").?;

    try std.testing.expect(s_exact > s_prefix);
    try std.testing.expect(s_prefix > s_scattered);
    try std.testing.expect(s_boundary > s_scattered);

    // Shorter candidate beats longer candidate on equal prefix
    const s_short = fuzzyScore("open", "open").?;
    const s_long = fuzzyScore("open", "open_recent_workspace_file").?;
    try std.testing.expect(s_short > s_long);
}

test "matchIndices returns exact matched byte positions" {
    var buf: [16]usize = undefined;
    const idxs = matchIndices("fs", "file_save", &buf);
    try std.testing.expectEqual(@as(usize, 2), idxs.len);
    try std.testing.expectEqual(@as(usize, 0), idxs[0]);
    try std.testing.expectEqual(@as(usize, 5), idxs[1]);

    // Prefers tight word-boundary match in "as_save"
    const idxs2 = matchIndices("save", "as_save", &buf);
    try std.testing.expectEqualSlices(usize, &.{ 3, 4, 5, 6 }, idxs2);

    // No match -> empty slice
    const none = matchIndices("zz", "file_save", &buf);
    try std.testing.expectEqual(@as(usize, 0), none.len);
}

test "FuzzyList filters, ranks, navigates, and selects original indices" {
    const items = [_][]const u8{
        "Open File",
        "Save File",
        "Save All",
        "Close Tab",
        "Quit",
    };
    var fl = try FuzzyList.init(std.testing.allocator, &items, .{ .page_size = 3 });
    defer fl.deinit();

    try std.testing.expectEqual(@as(usize, 5), fl.filteredCount());
    try std.testing.expectEqual(@as(?usize, 0), fl.selectedOriginalIndex());

    // Type "sa" -> matches "Save All", "Save File", and "Close Tab" ("s".."a"),
    // with prefix matches ranked above scattered match and shorter prefix winning.
    try std.testing.expectEqual(FuzzyList.Action.query_changed, try fl.handleKey(.{ .char = 's' }));
    try std.testing.expectEqual(FuzzyList.Action.query_changed, try fl.handleKey(.{ .char = 'a' }));
    try std.testing.expectEqual(@as(usize, 3), fl.filteredCount());
    try std.testing.expectEqualStrings("Save All", fl.selectedItem().?);
    try std.testing.expectEqual(@as(?usize, 2), fl.selectedOriginalIndex());

    // Down selects second match ("Save File", original index 1)
    try std.testing.expectEqual(FuzzyList.Action{ .selection_changed = 1 }, try fl.handleKey(.down));
    try std.testing.expectEqualStrings("Save File", fl.selectedItem().?);

    // Enter confirms original index 1
    try std.testing.expectEqual(FuzzyList.Action{ .selected = 1 }, try fl.handleKey(.enter));

    // Backspace twice restores all 5 items
    _ = try fl.handleKey(.backspace);
    _ = try fl.handleKey(.backspace);
    try std.testing.expectEqual(@as(usize, 5), fl.filteredCount());
}

test "FuzzyList renderWithPositions bubbles both input and list bounds and highlights matches" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const items = [_][]const u8{ "Save File", "Open File" };
    var fl = try FuzzyList.init(std.testing.allocator, &items, .{});
    defer fl.deinit();
    try fl.setQuery("sf");

    const root = fl.node();
    const res = try layout.renderTreeWithPositions(&root, .{ .x = 2, .y = 3, .w = 30, .h = 6 }, alloc);

    var found_input = false;
    var found_list = false;
    for (res.widget_positions) |wp| {
        if (wp.widget_ptr == fl.inputPtr()) {
            try std.testing.expectEqual(Rect{ .x = 2, .y = 3, .w = 30, .h = 1 }, wp.bounds);
            found_input = true;
        }
        if (wp.widget_ptr == fl.listPtr()) {
            try std.testing.expectEqual(Rect{ .x = 2, .y = 4, .w = 30, .h = 5 }, wp.bounds);
            found_list = true;
        }
    }
    try std.testing.expect(found_input);
    try std.testing.expect(found_list);

    // Verify match_style (accent bold) was emitted for matched characters
    var saw_match_style = false;
    for (res.commands) |cmd| {
        if (cmd == .set_style) {
            if (cmd.set_style.bold and cmd.set_style.fg != null) {
                saw_match_style = true;
            }
        }
    }
    try std.testing.expect(saw_match_style);
}

test "FuzzyList handles degenerate sizes 0x0..3x3 without leaks" {
    const items = [_][]const u8{ "Alpha", "Beta" };
    var fl = try FuzzyList.init(std.testing.allocator, &items, .{});
    defer fl.deinit();
    try fl.setQuery("a");

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const res = try fl.localWidget().renderWithPositionsFn.?(fl.localWidget().ptr, sz, arena.allocator());
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), res.commands.len);
        }
    }
}
