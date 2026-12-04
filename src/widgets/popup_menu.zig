const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Rect = layout.Rect;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const StyleColor = render_commands.StyleColor;

/// Maximum number of top-ranked fuzzy matches tracked on the stack (zero heap allocation).
pub const MAX_MATCHES: usize = 256;

fn isWordBoundary(candidate: []const u8, idx: usize) bool {
    if (idx == 0) return true;
    const prev = candidate[idx - 1];
    const curr = candidate[idx];
    if (prev == ' ' or prev == '_' or prev == '-' or prev == '/' or prev == '.' or prev == ':' or prev == '\\' or prev == '@') {
        return true;
    }
    // camelCase boundary
    if (std.ascii.isLower(prev) and std.ascii.isUpper(curr)) {
        return true;
    }
    return false;
}

const EvalResult = struct {
    score: i32,
    count: usize,
};

fn evaluateFromStart(
    query: []const u8,
    candidate: []const u8,
    first_pos: usize,
    out_buf: ?[]usize,
) ?EvalResult {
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

        // Start-of-string and word-boundary bonuses (includes after `/` and `@`)
        if (pos == 0) {
            score += 24;
        } else if (isWordBoundary(candidate, pos)) {
            score += 14;
        }

        // Consecutive streak bonus vs gap penalty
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

/// Pure case-insensitive subsequence fuzzy scorer.
/// Returns `null` if `query` is not a subsequence of `candidate`.
/// Rewards start-of-string, word boundaries (including `/` and `@`), consecutive
/// matches, exact case, and shorter candidates.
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
/// and returning the populated sub-slice. Zero heap allocation.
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

fn repeatGlyph(allocator: Allocator, glyph: []const u8, count: usize) ![]u8 {
    const buf = try allocator.alloc(u8, glyph.len * count);
    var idx: usize = 0;
    for (0..count) |_| {
        @memcpy(buf[idx .. idx + glyph.len], glyph);
        idx += glyph.len;
    }
    return buf;
}

fn truncateWithEllipsis(allocator: Allocator, text: []const u8, max_cols: usize) !struct { slice: []const u8, cols: usize } {
    if (max_cols == 0 or text.len == 0) {
        return .{ .slice = "", .cols = 0 };
    }
    const total_cols: usize = layout.utf8ColumnCount(text);
    if (total_cols <= max_cols) {
        return .{ .slice = text, .cols = total_cols };
    }
    if (max_cols == 1) {
        const s = layout.sliceToCols(text, 1);
        return .{ .slice = s.slice, .cols = s.cols };
    }
    const prefix = layout.sliceToCols(text, max_cols - 1);
    const ellipsis = "…";
    const out = try allocator.alloc(u8, prefix.slice.len + ellipsis.len);
    @memcpy(out[0..prefix.slice.len], prefix.slice);
    @memcpy(out[prefix.slice.len..], ellipsis);
    return .{ .slice = out, .cols = prefix.cols + 1 };
}

/// Lightweight floating inline autocomplete menu for `/slash` commands and `@file` mentions.
///
/// Operates directly over a borrowed `items: []const Item` slice with zero-allocation
/// stack-buffered fuzzy matching, rounded border, transparent background aesthetic,
/// keyboard navigation (`Up`/`Down`/`Tab`/`Enter`/`Escape`), and `HitMap`-friendly
/// `itemAtLocalY` click mapping.
pub const PopupMenu = struct {
    pub const Item = struct {
        label: []const u8,
        detail: []const u8 = "",
        tag: []const u8 = "",
    };

    pub const Anchor = enum {
        above,
        below,
    };

    pub const Action = union(enum) {
        none,
        selected: usize,
        dismissed,
    };

    pub const Options = struct {
        query: []const u8 = "",
        selected: usize = 0,
        max_visible: u16 = 6,
        anchor: Anchor = .above,
        title: ?[]const u8 = null,
        empty_text: []const u8 = "No matches",
        border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
        title_style: Style = .{ .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8), .bold = true },
        item_style: Style = .{},
        selected_style: Style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88), .bold = true },
        match_style: Style = .{ .fg = StyleColor.fromRgb(0x64, 0xB4, 0xFF), .bold = true },
        detail_style: Style = .{ .dim = true },
        tag_style: Style = .{ .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8), .dim = true },
        empty_style: Style = .{ .dim = true },
    };

    const MatchEntry = struct {
        index: usize,
        score: i32,
    };

    const MatchList = struct {
        entries: [MAX_MATCHES]MatchEntry = undefined,
        len: usize = 0,
        total_matches: usize = 0,

        fn slice(self: *const MatchList) []const MatchEntry {
            return self.entries[0..self.len];
        }
    };

    items: []const Item,
    query: []const u8 = "",
    selected: usize = 0,
    scroll_offset: usize = 0,
    max_visible: u16 = 6,
    anchor: Anchor = .above,
    title: ?[]const u8 = null,
    empty_text: []const u8 = "No matches",
    border_style: Style = .{ .fg = StyleColor.fromRgb(0x47, 0x55, 0x69) },
    title_style: Style = .{ .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8), .bold = true },
    item_style: Style = .{},
    selected_style: Style = .{ .fg = StyleColor.fromRgb(0x33, 0xFF, 0x88), .bold = true },
    match_style: Style = .{ .fg = StyleColor.fromRgb(0x64, 0xB4, 0xFF), .bold = true },
    detail_style: Style = .{ .dim = true },
    tag_style: Style = .{ .fg = StyleColor.fromRgb(0x94, 0xA3, 0xB8), .dim = true },
    empty_style: Style = .{ .dim = true },

    pub fn init(items: []const Item, opts: Options) PopupMenu {
        var menu: PopupMenu = .{
            .items = items,
            .query = opts.query,
            .selected = opts.selected,
            .scroll_offset = 0,
            .max_visible = opts.max_visible,
            .anchor = opts.anchor,
            .title = opts.title,
            .empty_text = opts.empty_text,
            .border_style = opts.border_style,
            .title_style = opts.title_style,
            .item_style = opts.item_style,
            .selected_style = opts.selected_style,
            .match_style = opts.match_style,
            .detail_style = opts.detail_style,
            .tag_style = opts.tag_style,
            .empty_style = opts.empty_style,
        };
        menu.clampSelection();
        return menu;
    }

    /// Update the filter query, resetting selection and scroll only when the query text changes.
    pub fn setQuery(self: *PopupMenu, query: []const u8) void {
        const changed = !std.mem.eql(u8, self.query, query);
        self.query = query;
        if (changed) {
            self.selected = 0;
            self.scroll_offset = 0;
        }
    }

    fn matchBetter(a: MatchEntry, b: MatchEntry) bool {
        if (a.score != b.score) return a.score > b.score;
        return a.index < b.index;
    }

    /// Compute sorted fuzzy matches on the stack with zero heap allocation.
    fn computeMatches(self: *const PopupMenu) MatchList {
        var list: MatchList = .{};
        for (self.items, 0..) |item, i| {
            const score = fuzzyScore(self.query, item.label) orelse continue;
            list.total_matches += 1;
            const entry: MatchEntry = .{ .index = i, .score = score };

            if (list.len < MAX_MATCHES) {
                list.entries[list.len] = entry;
                list.len += 1;
            } else {
                // Find the worst entry currently retained and replace if `entry` is better.
                var worst_idx: usize = 0;
                for (1..list.len) |j| {
                    if (matchBetter(list.entries[worst_idx], list.entries[j])) {
                        worst_idx = j;
                    }
                }
                if (matchBetter(entry, list.entries[worst_idx])) {
                    list.entries[worst_idx] = entry;
                }
            }
        }

        if (self.query.len > 0 and list.len > 1) {
            std.mem.sort(MatchEntry, list.entries[0..list.len], {}, struct {
                fn lessThan(_: void, a: MatchEntry, b: MatchEntry) bool {
                    return matchBetter(a, b);
                }
            }.lessThan);
        }

        return list;
    }

    fn clampSelectionWithCount(self: *PopupMenu, count: usize) void {
        if (count == 0) {
            self.selected = 0;
            self.scroll_offset = 0;
            return;
        }
        if (self.selected >= count) {
            self.selected = count - 1;
        }
        const vis: usize = @min(count, @as(usize, self.max_visible));
        if (vis == 0) {
            self.scroll_offset = 0;
            return;
        }
        const max_offset = count -| vis;
        if (self.scroll_offset > max_offset) {
            self.scroll_offset = max_offset;
        }
        if (self.selected < self.scroll_offset) {
            self.scroll_offset = self.selected;
        } else if (self.selected >= self.scroll_offset + vis) {
            self.scroll_offset = self.selected - vis + 1;
        }
    }

    pub fn clampSelection(self: *PopupMenu) void {
        const matches = self.computeMatches();
        self.clampSelectionWithCount(matches.len);
    }

    /// Total number of matching items (capped at `MAX_MATCHES` for ranked display).
    pub fn matchCount(self: *const PopupMenu) usize {
        return self.computeMatches().len;
    }

    /// Number of currently visible item rows (`@min(matchCount(), max_visible)`).
    pub fn visibleCount(self: *const PopupMenu) usize {
        if (self.max_visible == 0) return 0;
        return @min(self.matchCount(), @as(usize, self.max_visible));
    }

    /// Original index in `self.items` for the currently selected match, or `null` if no matches.
    pub fn selectedIndex(self: *const PopupMenu) ?usize {
        const matches = self.computeMatches();
        if (matches.len == 0) return null;
        const sel = @min(self.selected, matches.len - 1);
        return matches.entries[sel].index;
    }

    /// Currently selected `Item`, or `null` if there are no matches.
    pub fn selectedItem(self: *const PopupMenu) ?Item {
        const idx = self.selectedIndex() orelse return null;
        return self.items[idx];
    }

    /// Handle keyboard navigation and confirmation:
    /// `Up` / `Down` move selection, `Tab` / `Enter` return `.{ .selected = item_index }`,
    /// `Escape` returns `.dismissed`.
    pub fn handleKey(self: *PopupMenu, key: Key) Action {
        const matches = self.computeMatches();
        self.clampSelectionWithCount(matches.len);

        switch (key) {
            .escape => return .dismissed,
            .up => {
                if (matches.len == 0) return .none;
                if (self.selected > 0) {
                    self.selected -= 1;
                    self.clampSelectionWithCount(matches.len);
                }
                return .none;
            },
            .down => {
                if (matches.len == 0) return .none;
                if (self.selected + 1 < matches.len) {
                    self.selected += 1;
                    self.clampSelectionWithCount(matches.len);
                }
                return .none;
            },
            .tab, .enter => {
                if (matches.len == 0) return .none;
                const sel = @min(self.selected, matches.len - 1);
                return .{ .selected = matches.entries[sel].index };
            },
            else => return .none,
        }
    }

    /// Map a widget-local `local_y` (from `HitMap`) to the original `items` index.
    /// Row `0` is the top rounded border (`null`); rows `1 .. visibleCount()` map to
    /// visible matches; the bottom border and out-of-range rows return `null`.
    pub fn itemAtLocalY(self: *const PopupMenu, local_y: u16) ?usize {
        if (local_y == 0 or self.max_visible == 0) return null;
        const matches = self.computeMatches();
        if (matches.len == 0) return null;

        const vis: usize = @min(matches.len, @as(usize, self.max_visible));
        const row: usize = local_y - 1;
        if (row >= vis) return null;

        const start = @min(self.scroll_offset, matches.len -| vis);
        const match_idx = start + row;
        if (match_idx >= matches.len) return null;
        return matches.entries[match_idx].index;
    }

    /// Compute a screen `Rect` for anchoring this popup `.above` or `.below` `(cursor_x, cursor_y)`
    /// within `bounds`, flipping automatically when the preferred side lacks vertical room.
    pub fn anchorRect(self: *const PopupMenu, cursor_x: u16, cursor_y: u16, bounds: Rect) Rect {
        if (bounds.w == 0 or bounds.h == 0) {
            return .{ .x = bounds.x, .y = bounds.y, .w = 0, .h = 0 };
        }
        const pref_w = @min(self.measureWidth(), bounds.w);
        const pref_h = @min(self.measureHeight(), bounds.h);

        const max_x = bounds.x + (bounds.w -| pref_w);
        const x = std.math.clamp(cursor_x, bounds.x, max_x);

        const space_above: u16 = cursor_y -| bounds.y;
        const space_below: u16 = (bounds.y + bounds.h) -| (cursor_y +| 1);

        const place_above = switch (self.anchor) {
            .above => space_above >= pref_h or space_above >= space_below,
            .below => !(space_below >= pref_h or space_below >= space_above),
        };

        if (place_above) {
            const h = @min(pref_h, space_above);
            const y = cursor_y -| h;
            return .{ .x = x, .y = y, .w = pref_w, .h = h };
        } else {
            const y = @min(cursor_y +| 1, bounds.y + bounds.h);
            const h = @min(pref_h, (bounds.y + bounds.h) -| y);
            return .{ .x = x, .y = y, .w = pref_w, .h = h };
        }
    }

    pub fn measureWidth(self: *const PopupMenu) u16 {
        // Borders (2) + inner padding (2) + marker ("▸ " = 2) = 6 base cols.
        var max_inner: usize = layout.utf8ColumnCount(self.empty_text) + 2;
        if (self.title) |t| {
            max_inner = @max(max_inner, @as(usize, layout.utf8ColumnCount(t)) + 4);
        }
        for (self.items) |item| {
            var row_w: usize = 2 + @as(usize, layout.utf8ColumnCount(item.label));
            if (item.detail.len > 0) {
                row_w += 2 + @as(usize, layout.utf8ColumnCount(item.detail));
            }
            if (item.tag.len > 0) {
                row_w += 2 + @as(usize, layout.utf8ColumnCount(item.tag));
            }
            max_inner = @max(max_inner, row_w);
        }
        // Border left/right + 1-col padding each side = +4.
        return @intCast(@min(max_inner + 4, 65535));
    }

    pub fn measureHeight(self: *const PopupMenu) u16 {
        const inner_rows: usize = @max(@as(usize, 1), self.visibleCount());
        return @intCast(@min(inner_rows + 2, 65535));
    }

    pub fn localWidget(self: *const PopupMenu) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(@constCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const PopupMenu) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .fit = .{} }, .h = .{ .fixed = self.measureHeight() } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const PopupMenu, sizing: layout.Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const PopupMenu = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const PopupMenu = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    fn drawStyledText(
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        x: usize,
        y: usize,
        text: []const u8,
        st: Style,
    ) !void {
        if (text.len == 0) return;
        try commands.append(allocator, .{ .move_cursor = .{ .x = @intCast(x), .y = @intCast(y) } });
        const has_style = !st.isEmpty();
        if (has_style) try commands.append(allocator, .{ .set_style = st });
        try commands.append(allocator, .{ .draw_text = .{ .text = text } });
        if (has_style) try commands.append(allocator, .reset_attributes);
    }

    fn drawHighlightedLabel(
        self: *const PopupMenu,
        commands: *std.ArrayListUnmanaged(DrawCommand),
        allocator: Allocator,
        start_x: usize,
        y: usize,
        label: []const u8,
        max_cols: usize,
        base_style: Style,
    ) !usize {
        if (max_cols == 0 or label.len == 0) return 0;

        const trunc = try truncateWithEllipsis(allocator, label, max_cols);
        if (trunc.cols == 0) return 0;

        if (self.query.len == 0) {
            try drawStyledText(commands, allocator, start_x, y, trunc.slice, base_style);
            return trunc.cols;
        }

        var idx_buf: [64]usize = undefined;
        const matched = matchIndices(self.query, label, &idx_buf);
        if (matched.len == 0) {
            try drawStyledText(commands, allocator, start_x, y, trunc.slice, base_style);
            return trunc.cols;
        }

        // Emit contiguous runs of normal vs match-highlighted bytes within `trunc.slice`.
        // Exclude any appended ellipsis from match highlighting.
        const shown = trunc.slice;
        const was_truncated = layout.utf8ColumnCount(label) > max_cols and max_cols >= 2;
        const match_byte_limit: usize = if (was_truncated and shown.len >= "…".len)
            shown.len - "…".len
        else
            shown.len;

        var match_st = self.match_style;
        if (base_style.bold) match_st.bold = true;

        var pos: usize = 0;
        var col: usize = start_x;
        var mi: usize = 0;

        while (pos < shown.len) {
            while (mi < matched.len and matched[mi] < pos) : (mi += 1) {}
            const is_match = (pos < match_byte_limit and mi < matched.len and matched[mi] == pos);
            const run_start = pos;

            if (is_match) {
                while (pos < match_byte_limit and mi < matched.len and matched[mi] == pos) {
                    const cp_len = std.unicode.utf8ByteSequenceLength(shown[pos]) catch 1;
                    pos += @min(cp_len, match_byte_limit - pos);
                    mi += 1;
                }
            } else {
                const next_m = if (mi < matched.len and matched[mi] < match_byte_limit) matched[mi] else shown.len;
                pos = if (next_m > run_start) next_m else shown.len;
            }

            const run = shown[run_start..pos];
            const run_cols: usize = layout.utf8ColumnCount(run);
            if (run_cols > 0) {
                try drawStyledText(commands, allocator, col, y, run, if (is_match) match_st else base_style);
                col += run_cols;
            }
        }

        return col - start_x;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const PopupMenu = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const matches = self.computeMatches();
        const max_w: usize = size.w;
        const max_h: usize = size.h;
        const use_border = max_w >= 4 and max_h >= 3;

        if (!use_border) {
            // Degenerate compact fallback (1x1..3x3): borderless clipped rows, zero overflow.
            if (matches.len == 0) {
                const s = layout.sliceToCols(self.empty_text, max_w);
                try drawStyledText(&commands, allocator, 0, 0, s.slice, self.empty_style);
                return commands.toOwnedSlice(allocator);
            }
            const vis = @min(matches.len, @min(max_h, @as(usize, @max(self.max_visible, 1))));
            const sel = @min(self.selected, matches.len - 1);
            const start = @min(self.scroll_offset, matches.len -| vis);
            for (0..vis) |row| {
                const m_idx = start + row;
                const item = self.items[matches.entries[m_idx].index];
                const st = if (m_idx == sel) self.selected_style else self.item_style;
                const s = layout.sliceToCols(item.label, max_w);
                try drawStyledText(&commands, allocator, 0, row, s.slice, st);
            }
            return commands.toOwnedSlice(allocator);
        }

        const inner_w: usize = max_w - 2;
        const avail_rows: usize = max_h - 2;
        const vis: usize = if (matches.len == 0 or self.max_visible == 0)
            0
        else
            @min(matches.len, @min(avail_rows, @as(usize, self.max_visible)));
        const body_rows: usize = @max(@as(usize, 1), vis);
        const bottom_y: usize = body_rows + 1;

        // Top rounded border: ╭─ Title ───╮
        try drawStyledText(&commands, allocator, 0, 0, "╭", self.border_style);
        var top_x: usize = 1;
        if (self.title) |t| {
            if (t.len > 0 and inner_w >= 4) {
                try drawStyledText(&commands, allocator, top_x, 0, "─ ", self.border_style);
                top_x += 2;
                const max_title_cols = inner_w -| 3;
                const trunc_t = try truncateWithEllipsis(allocator, t, max_title_cols);
                if (trunc_t.cols > 0) {
                    try drawStyledText(&commands, allocator, top_x, 0, trunc_t.slice, self.title_style);
                    top_x += trunc_t.cols;
                }
                if (top_x < max_w - 1) {
                    try drawStyledText(&commands, allocator, top_x, 0, " ", self.border_style);
                    top_x += 1;
                }
            }
        }
        if (top_x < max_w - 1) {
            const fill_len = (max_w - 1) - top_x;
            const bar = try repeatGlyph(allocator, "─", fill_len);
            try drawStyledText(&commands, allocator, top_x, 0, bar, self.border_style);
        }
        try drawStyledText(&commands, allocator, max_w - 1, 0, "╮", self.border_style);

        // Inner rows
        if (vis == 0) {
            try drawStyledText(&commands, allocator, 0, 1, "│", self.border_style);
            const content_w = inner_w -| 2;
            if (content_w > 0) {
                const trunc_e = try truncateWithEllipsis(allocator, self.empty_text, content_w);
                try drawStyledText(&commands, allocator, 2, 1, trunc_e.slice, self.empty_style);
            }
            try drawStyledText(&commands, allocator, max_w - 1, 1, "│", self.border_style);
        } else {
            const sel = @min(self.selected, matches.len - 1);
            const start = @min(self.scroll_offset, matches.len -| vis);

            for (0..vis) |row| {
                const y = 1 + row;
                const m_idx = start + row;
                const item = self.items[matches.entries[m_idx].index];
                const is_sel = (m_idx == sel);
                const row_st = if (is_sel) self.selected_style else self.item_style;

                try drawStyledText(&commands, allocator, 0, y, "│", self.border_style);

                // Inner content area is [2 .. max_w - 2) when inner_w >= 4, else [1 .. max_w - 1).
                const pad_x: usize = if (inner_w >= 4) 1 else 0;
                var cx: usize = 1 + pad_x;
                const right_limit: usize = max_w - 1 - pad_x;

                // Selection indicator "▸ " or "  "
                if (right_limit -| cx >= 3) {
                    const marker = if (is_sel) "▸ " else "  ";
                    try drawStyledText(&commands, allocator, cx, y, marker, row_st);
                    cx += 2;
                }

                // Reserve right-aligned tag if present and enough space remains.
                var tag_cols: usize = 0;
                var tag_slice: []const u8 = "";
                if (item.tag.len > 0) {
                    const tc: usize = layout.utf8ColumnCount(item.tag);
                    if (right_limit -| cx > tc + 4) {
                        tag_cols = tc;
                        tag_slice = item.tag;
                    }
                }
                const main_limit = if (tag_cols > 0) right_limit - tag_cols - 1 else right_limit;

                // Label (with fuzzy match highlighting)
                const label_avail = main_limit -| cx;
                if (label_avail > 0) {
                    const label_drawn = try self.drawHighlightedLabel(
                        &commands,
                        allocator,
                        cx,
                        y,
                        item.label,
                        label_avail,
                        row_st,
                    );
                    cx += label_drawn;
                }

                // Detail text (dimmed, separated by 2 spaces if room)
                if (item.detail.len > 0 and main_limit > cx + 3) {
                    cx += 2;
                    const det_avail = main_limit -| cx;
                    const trunc_d = try truncateWithEllipsis(allocator, item.detail, det_avail);
                    if (trunc_d.cols > 0) {
                        try drawStyledText(&commands, allocator, cx, y, trunc_d.slice, self.detail_style);
                    }
                }

                // Right-aligned tag
                if (tag_cols > 0) {
                    const tag_x = right_limit - tag_cols;
                    try drawStyledText(&commands, allocator, tag_x, y, tag_slice, self.tag_style);
                }

                try drawStyledText(&commands, allocator, max_w - 1, y, "│", self.border_style);
            }
        }

        // Bottom rounded border: ╰──────── 3/12 ╯
        try drawStyledText(&commands, allocator, 0, bottom_y, "╰", self.border_style);
        var counter_buf: [24]u8 = undefined;
        const counter: []const u8 = if (matches.total_matches > vis and vis > 0)
            std.fmt.bufPrint(&counter_buf, " {d}/{d} ", .{ @min(self.selected + 1, matches.len), matches.total_matches }) catch ""
        else
            "";

        if (counter.len > 0 and inner_w >= counter.len + 2) {
            const left_fill = inner_w - counter.len - 1;
            if (left_fill > 0) {
                const bar = try repeatGlyph(allocator, "─", left_fill);
                try drawStyledText(&commands, allocator, 1, bottom_y, bar, self.border_style);
            }
            const owned_counter = try allocator.dupe(u8, counter);
            try drawStyledText(&commands, allocator, 1 + left_fill, bottom_y, owned_counter, self.title_style);
            try drawStyledText(&commands, allocator, 1 + left_fill + counter.len, bottom_y, "─", self.border_style);
        } else if (inner_w > 0) {
            const bar = try repeatGlyph(allocator, "─", inner_w);
            try drawStyledText(&commands, allocator, 1, bottom_y, bar, self.border_style);
        }
        try drawStyledText(&commands, allocator, max_w - 1, bottom_y, "╯", self.border_style);

        return commands.toOwnedSlice(allocator);
    }
};

// ============================================================================
// Unit Tests
// ============================================================================

fn assertCommandsWithinBounds(commands: []const DrawCommand, max_w: u16, max_h: u16) !void {
    var cx: usize = 0;
    var cy: usize = 0;
    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                cx = pos.x;
                cy = pos.y;
                try std.testing.expect(cx < max_w or (max_w == 0 and cx == 0));
                try std.testing.expect(cy < max_h or (max_h == 0 and cy == 0));
            },
            .draw_text => |dt| {
                const cols: usize = layout.utf8ColumnCount(dt.text);
                try std.testing.expect(cx + cols <= max_w);
                try std.testing.expect(cy < max_h);
                cx += cols;
            },
            else => {},
        }
    }
}

fn concatDrawText(allocator: Allocator, commands: []const DrawCommand) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (commands) |cmd| {
        if (cmd == .draw_text) {
            try out.appendSlice(allocator, cmd.draw_text.text);
        }
    }
    return out.toOwnedSlice(allocator);
}

test "fuzzyScore ranks exact, prefix, and word-boundary matches above scattered subsequences" {
    try std.testing.expectEqual(@as(?i32, 0), fuzzyScore("", "/clear"));
    try std.testing.expectEqual(@as(?i32, null), fuzzyScore("xyz", "/clear"));

    const s_exact = fuzzyScore("/clear", "/clear").?;
    const s_prefix = fuzzyScore("/cl", "/clear").?;
    const s_boundary = fuzzyScore("cl", "/clear").?;
    const s_scattered = fuzzyScore("cl", "xx_c_yy_l_zz").?;

    try std.testing.expect(s_exact > s_prefix);
    try std.testing.expect(s_boundary > s_scattered);

    // Case-insensitive matching
    try std.testing.expect(fuzzyScore("CL", "/clear") != null);
    try std.testing.expect(fuzzyScore("sb", "@src/widgets/status_bar.zig") != null);
}

test "PopupMenu filters, ranks, and handles keyboard navigation" {
    const items = [_]PopupMenu.Item{
        .{ .label = "/help", .detail = "Show commands", .tag = "cmd" },
        .{ .label = "/clear", .detail = "Clear conversation", .tag = "cmd" },
        .{ .label = "/compact", .detail = "Compact context", .tag = "cmd" },
        .{ .label = "/model", .detail = "Switch model", .tag = "cmd" },
    };

    var menu = PopupMenu.init(&items, .{ .title = "Commands", .max_visible = 3 });
    try std.testing.expectEqual(@as(usize, 4), menu.matchCount());
    try std.testing.expectEqual(@as(usize, 3), menu.visibleCount());
    try std.testing.expectEqual(@as(?usize, 0), menu.selectedIndex());
    try std.testing.expectEqualStrings("/help", menu.selectedItem().?.label);

    // Move down and select with Enter
    try std.testing.expectEqual(PopupMenu.Action.none, menu.handleKey(.down));
    try std.testing.expectEqual(@as(?usize, 1), menu.selectedIndex());
    try std.testing.expectEqual(PopupMenu.Action{ .selected = 1 }, menu.handleKey(.enter));

    // Move up and select with Tab
    try std.testing.expectEqual(PopupMenu.Action.none, menu.handleKey(.up));
    try std.testing.expectEqual(@as(?usize, 0), menu.selectedIndex());
    try std.testing.expectEqual(PopupMenu.Action{ .selected = 0 }, menu.handleKey(.tab));

    // Escape dismisses
    try std.testing.expectEqual(PopupMenu.Action.dismissed, menu.handleKey(.escape));

    // Query filters and ranks "/compact" and "/clear"
    menu.setQuery("comp");
    try std.testing.expectEqual(@as(usize, 1), menu.matchCount());
    try std.testing.expectEqual(@as(usize, 1), menu.visibleCount());
    try std.testing.expectEqual(@as(?usize, 2), menu.selectedIndex());
    try std.testing.expectEqualStrings("/compact", menu.selectedItem().?.label);
    try std.testing.expectEqual(PopupMenu.Action{ .selected = 2 }, menu.handleKey(.tab));

    // No-match state
    menu.setQuery("zzzzz");
    try std.testing.expectEqual(@as(usize, 0), menu.matchCount());
    try std.testing.expectEqual(@as(usize, 0), menu.visibleCount());
    try std.testing.expectEqual(@as(?usize, null), menu.selectedIndex());
    try std.testing.expectEqual(@as(?PopupMenu.Item, null), menu.selectedItem());
    try std.testing.expectEqual(PopupMenu.Action.none, menu.handleKey(.enter));
    try std.testing.expectEqual(PopupMenu.Action.none, menu.handleKey(.down));
    try std.testing.expectEqual(PopupMenu.Action.dismissed, menu.handleKey(.escape));
}

test "PopupMenu.itemAtLocalY maps HitMap coordinates to original indices with scrolling" {
    const items = [_]PopupMenu.Item{
        .{ .label = "@src/a.zig" },
        .{ .label = "@src/b.zig" },
        .{ .label = "@src/c.zig" },
        .{ .label = "@src/d.zig" },
    };

    var menu = PopupMenu.init(&items, .{ .max_visible = 2 });
    // Row 0 is top border -> null
    try std.testing.expectEqual(@as(?usize, null), menu.itemAtLocalY(0));
    try std.testing.expectEqual(@as(?usize, 0), menu.itemAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, 1), menu.itemAtLocalY(2));
    // Row 3 is bottom border -> null
    try std.testing.expectEqual(@as(?usize, null), menu.itemAtLocalY(3));

    // Scroll down to index 2
    _ = menu.handleKey(.down); // 1
    _ = menu.handleKey(.down); // 2 -> scroll_offset becomes 1
    try std.testing.expectEqual(@as(?usize, 1), menu.itemAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, 2), menu.itemAtLocalY(2));
    try std.testing.expectEqual(@as(?usize, null), menu.itemAtLocalY(3));

    // Filtered query maps back to original index (index 3 for "d")
    menu.setQuery("d");
    try std.testing.expectEqual(@as(?usize, 3), menu.itemAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, null), menu.itemAtLocalY(2));
}

test "PopupMenu.anchorRect positions above and below with automatic flipping" {
    const items = [_]PopupMenu.Item{
        .{ .label = "/clear" },
        .{ .label = "/compact" },
    };
    const bounds: Rect = .{ .x = 0, .y = 0, .w = 80, .h = 24 };

    var above_menu = PopupMenu.init(&items, .{ .anchor = .above });
    const r_above = above_menu.anchorRect(10, 20, bounds);
    try std.testing.expectEqual(@as(u16, 4), r_above.h);
    try std.testing.expectEqual(@as(u16, 16), r_above.y);

    // Near top edge: flips below cursor
    const r_flip = above_menu.anchorRect(10, 1, bounds);
    try std.testing.expectEqual(@as(u16, 2), r_flip.y);

    var below_menu = PopupMenu.init(&items, .{ .anchor = .below });
    const r_below = below_menu.anchorRect(10, 5, bounds);
    try std.testing.expectEqual(@as(u16, 6), r_below.y);
}

test "PopupMenu renders rounded border, transparent bg, highlights, empty state, and 0x0..3x3" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const items = [_]PopupMenu.Item{
        .{ .label = "/clear", .detail = "Reset chat", .tag = "cmd" },
        .{ .label = "/compact", .detail = "Summarize", .tag = "cmd" },
    };

    var menu = PopupMenu.init(&items, .{ .title = "Slash", .query = "cl" });
    const cmds = try menu.localWidget().view(.{ .w = 40, .h = 6 }, alloc);
    try assertCommandsWithinBounds(cmds, 40, 6);

    const text = try concatDrawText(alloc, cmds);
    try std.testing.expect(std.mem.indexOf(u8, text, "╭") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "╰") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Slash") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "/clear") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "cmd") != null);

    // Transparent background aesthetic: no default style sets an opaque bg.
    for (cmds) |cmd| {
        if (cmd == .set_style) {
            try std.testing.expectEqual(@as(?StyleColor, null), cmd.set_style.bg);
        }
    }

    // Empty / no-match render
    menu.setQuery("nomatch");
    const empty_cmds = try menu.localWidget().view(.{ .w = 30, .h = 3 }, alloc);
    try assertCommandsWithinBounds(empty_cmds, 30, 3);
    const empty_text = try concatDrawText(alloc, empty_cmds);
    try std.testing.expect(std.mem.indexOf(u8, empty_text, "No matches") != null);

    // Degenerate sizes 0x0..3x3
    menu.setQuery("");
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 2 },
        .{ .w = 2, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 4, .h = 3 },
    };
    for (sizes) |sz| {
        const c = try menu.localWidget().view(sz, alloc);
        if (sz.w == 0 or sz.h == 0) {
            try std.testing.expectEqual(@as(usize, 0), c.len);
        } else {
            try assertCommandsWithinBounds(c, sz.w, sz.h);
        }
    }

    // node() and nodeSized()
    const n = menu.node();
    try std.testing.expect(n.content == .local_widget);
    const custom: layout.Sizing = .{ .w = .{ .fixed = 32 }, .h = .{ .fixed = 5 } };
    const ns = menu.nodeSized(custom);
    try std.testing.expectEqual(custom, ns.sizing);
}

test "PopupMenu handles empty items slice and zero leaks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const empty_items = [_]PopupMenu.Item{};
    var menu = PopupMenu.init(&empty_items, .{});
    try std.testing.expectEqual(@as(usize, 0), menu.matchCount());
    try std.testing.expectEqual(@as(usize, 0), menu.visibleCount());
    try std.testing.expectEqual(@as(?usize, null), menu.selectedIndex());
    try std.testing.expectEqual(@as(?PopupMenu.Item, null), menu.selectedItem());
    try std.testing.expectEqual(@as(?usize, null), menu.itemAtLocalY(1));

    const cmds = try menu.localWidget().view(.{ .w = 24, .h = 3 }, arena.allocator());
    try assertCommandsWithinBounds(cmds, 24, 3);
}

test "PopupMenu truncates highlighted labels cleanly at narrow widths and shows scroll counter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const items = [_]PopupMenu.Item{
        .{ .label = "@src/widgets/status_bar.zig", .detail = "HUD status bar", .tag = "file" },
        .{ .label = "@src/widgets/popup_menu.zig", .detail = "Autocomplete popup", .tag = "file" },
        .{ .label = "@src/widgets/markdown.zig", .detail = "Markdown viewer", .tag = "file" },
        .{ .label = "@src/widgets/text_area.zig", .detail = "Multiline editor", .tag = "file" },
    };

    var menu = PopupMenu.init(&items, .{ .title = "Files", .query = "zig", .max_visible = 2 });
    const widths = [_]u16{ 4, 6, 8, 12, 18, 28 };
    for (widths) |w| {
        const cmds = try menu.localWidget().view(.{ .w = w, .h = 4 }, alloc);
        try assertCommandsWithinBounds(cmds, w, 4);
    }

    const wide_cmds = try menu.localWidget().view(.{ .w = 32, .h = 4 }, alloc);
    const wide_text = try concatDrawText(alloc, wide_cmds);
    try std.testing.expect(std.mem.indexOf(u8, wide_text, "1/4") != null);
}
