const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");
const Key = @import("thermite").terminal.Key;

const LayoutNode = layout.LayoutNode;
const LocalWidgetVTable = layout.LocalWidgetVTable;
const LayoutSize = layout.Size;
const Sizing = layout.Sizing;
const DrawCommand = render_commands.DrawCommand;
const Style = render_commands.Style;
const sliceToCols = layout.sliceToCols;

/// A single node in a flattened hierarchical tree.
/// Nodes are ordered in pre-order traversal; nesting is represented by `depth`.
pub const TreeNode = struct {
    label: []const u8,
    depth: u16 = 0,
    is_branch: bool = false,
    expanded: bool = false,
    icon: []const u8 = "",
    tag: []const u8 = "",
};

/// Action returned by `TreeView.handleKey`.
pub const Action = enum {
    none,
    moved,
    toggled,
    activated,
};

/// Minimalist, transparent-background expandable tree widget with guide lines,
/// chevrons, optional icons, right-aligned tags, scrolling, and HitMap row lookup.
pub const TreeView = struct {
    pub const Options = struct {
        selected: usize = 0,
        hovered: ?usize = null,
        viewport_height: usize = 10,
        focused: bool = true,
        chevron_expanded: []const u8 = "▾ ",
        chevron_collapsed: []const u8 = "▸ ",
        leaf_prefix: []const u8 = "  ",
        guide_vertical: []const u8 = "│ ",
        guide_blank: []const u8 = "  ",
        guide_branch: []const u8 = "├─",
        guide_last: []const u8 = "└─",
        style: Style = .{},
        branch_style: Style = .{},
        guide_style: Style = .{ .dim = true },
        tag_style: Style = .{ .dim = true },
        selected_style: Style = .{ .bold = true, .reverse = true },
        hover_style: Style = .{},
    };

    nodes: []TreeNode,
    /// Selected index in visible-row coordinates (`0..visibleCount()`).
    selected: usize = 0,
    /// Hovered underlying node index in `self.nodes` (matches `rowAtLocalY`).
    hovered: ?usize = null,
    /// First visible row index rendered at `y = 0`.
    scroll_offset: usize = 0,
    /// Viewport height hint for page navigation and scroll clamping.
    viewport_height: usize = 10,
    focused: bool = true,
    chevron_expanded: []const u8 = "▾ ",
    chevron_collapsed: []const u8 = "▸ ",
    leaf_prefix: []const u8 = "  ",
    guide_vertical: []const u8 = "│ ",
    guide_blank: []const u8 = "  ",
    guide_branch: []const u8 = "├─",
    guide_last: []const u8 = "└─",
    style: Style = .{},
    branch_style: Style = .{},
    guide_style: Style = .{ .dim = true },
    tag_style: Style = .{ .dim = true },
    selected_style: Style = .{ .bold = true, .reverse = true },
    hover_style: Style = .{},

    pub fn init(nodes: []TreeNode, opts: Options) TreeView {
        var self = TreeView{
            .nodes = nodes,
            .selected = opts.selected,
            .hovered = opts.hovered,
            .scroll_offset = 0,
            .viewport_height = @max(opts.viewport_height, 1),
            .focused = opts.focused,
            .chevron_expanded = opts.chevron_expanded,
            .chevron_collapsed = opts.chevron_collapsed,
            .leaf_prefix = opts.leaf_prefix,
            .guide_vertical = opts.guide_vertical,
            .guide_blank = opts.guide_blank,
            .guide_branch = opts.guide_branch,
            .guide_last = opts.guide_last,
            .style = opts.style,
            .branch_style = opts.branch_style,
            .guide_style = opts.guide_style,
            .tag_style = opts.tag_style,
            .selected_style = opts.selected_style,
            .hover_style = opts.hover_style,
        };
        const vis = self.visibleCount();
        self.selected = if (vis == 0) 0 else @min(opts.selected, vis - 1);
        self.ensureVisible(self.viewport_height);
        return self;
    }

    /// Returns true iff `target_idx` is visible under the current branch expansion state.
    /// A node at `depth > 0` is visible iff all of its enclosing ancestor branches
    /// (`depth < node.depth`) have `expanded == true`.
    pub fn isNodeVisible(self: *const TreeView, target_idx: usize) bool {
        if (target_idx >= self.nodes.len) return false;
        var hidden_below: ?u16 = null;
        for (self.nodes[0 .. target_idx + 1], 0..) |n, idx| {
            if (hidden_below) |d| {
                if (n.depth > d) {
                    if (idx == target_idx) return false;
                    continue;
                }
                hidden_below = null;
            }
            if (idx == target_idx) return true;
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
        }
        return false;
    }

    /// Count the number of currently visible nodes.
    pub fn visibleCount(self: *const TreeView) usize {
        var count: usize = 0;
        var hidden_below: ?u16 = null;
        for (self.nodes) |n| {
            if (hidden_below) |d| {
                if (n.depth > d) continue;
                hidden_below = null;
            }
            count += 1;
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
        }
        return count;
    }

    /// Map a visible row index (`0..visibleCount()`) to its underlying index in `self.nodes`.
    pub fn visibleNodeIndex(self: *const TreeView, vis_idx: usize) ?usize {
        var vis: usize = 0;
        var hidden_below: ?u16 = null;
        for (self.nodes, 0..) |n, idx| {
            if (hidden_below) |d| {
                if (n.depth > d) continue;
                hidden_below = null;
            }
            if (vis == vis_idx) return idx;
            vis += 1;
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
        }
        return null;
    }

    /// Map an underlying index in `self.nodes` to its visible row index, or `null` if hidden.
    pub fn nodeToVisibleIndex(self: *const TreeView, target_idx: usize) ?usize {
        if (target_idx >= self.nodes.len) return null;
        var vis: usize = 0;
        var hidden_below: ?u16 = null;
        for (self.nodes[0 .. target_idx + 1], 0..) |n, idx| {
            if (hidden_below) |d| {
                if (n.depth > d) {
                    if (idx == target_idx) return null;
                    continue;
                }
                hidden_below = null;
            }
            if (idx == target_idx) return vis;
            vis += 1;
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
        }
        return null;
    }

    /// Populate `out_buf` with the underlying node indices of all visible nodes,
    /// returning the populated sub-slice.
    pub fn visibleIndices(self: *const TreeView, out_buf: []usize) []usize {
        var written: usize = 0;
        var hidden_below: ?u16 = null;
        for (self.nodes, 0..) |n, idx| {
            if (hidden_below) |d| {
                if (n.depth > d) continue;
                hidden_below = null;
            }
            if (written < out_buf.len) {
                out_buf[written] = idx;
                written += 1;
            }
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
        }
        return out_buf[0..written];
    }

    /// Currently selected visible row index (clamped to valid range, or 0 when empty).
    pub fn selectedVisibleIndex(self: *const TreeView) usize {
        const vis = self.visibleCount();
        if (vis == 0) return 0;
        return @min(self.selected, vis - 1);
    }

    /// Underlying index into `self.nodes` for the currently selected visible row.
    pub fn selectedNodeIndex(self: *const TreeView) ?usize {
        const vis = self.visibleCount();
        if (vis == 0) return null;
        return self.visibleNodeIndex(@min(self.selected, vis - 1));
    }

    /// Convenience accessor for the currently selected `TreeNode`.
    pub fn selectedNode(self: *const TreeView) ?*const TreeNode {
        const idx = self.selectedNodeIndex() orelse return null;
        return &self.nodes[idx];
    }

    /// Ensure `scroll_offset` keeps `selected` inside a viewport of `visible_rows`
    /// and never scrolls past the end when all visible nodes fit.
    pub fn ensureVisible(self: *TreeView, visible_rows: usize) void {
        const vis = self.visibleCount();
        if (vis == 0) {
            self.selected = 0;
            self.scroll_offset = 0;
            return;
        }
        if (self.selected >= vis) {
            self.selected = vis - 1;
        }
        if (visible_rows == 0) {
            self.scroll_offset = 0;
            return;
        }
        const max_offset = vis -| visible_rows;
        if (self.scroll_offset > max_offset) {
            self.scroll_offset = max_offset;
        }
        if (self.selected < self.scroll_offset) {
            self.scroll_offset = self.selected;
        } else if (self.selected >= self.scroll_offset + visible_rows) {
            self.scroll_offset = self.selected - visible_rows + 1;
        }
    }

    /// Update viewport height (call on init/resize so scrolling matches real pane height).
    pub fn setViewportHeight(self: *TreeView, rows: usize) void {
        self.viewport_height = @max(rows, 1);
        self.ensureVisible(self.viewport_height);
    }

    /// Rebind the backing node slice safely and clamp `selected`, `scroll_offset`,
    /// and `hovered` when out of range for the new visible node set.
    pub fn setNodes(self: *TreeView, nodes: []TreeNode) void {
        self.nodes = nodes;
        if (self.hovered) |h| {
            if (h >= nodes.len or !self.isNodeVisible(h)) {
                self.hovered = null;
            }
        }
        self.ensureVisible(self.viewport_height);
    }

    /// Return the underlying node index rendered at `local_y` (0-based within widget bounds),
    /// or `null` if `local_y` is below the last visible node.
    pub fn rowAtLocalY(self: *const TreeView, local_y: u16) ?usize {
        const vis = self.visibleCount();
        if (vis == 0) return null;
        const clamped_sel = @min(self.selected, vis - 1);
        var start = self.scroll_offset;
        const max_start = vis -| self.viewport_height;
        if (start > max_start) start = max_start;
        if (clamped_sel < start) {
            start = clamped_sel;
        } else if (clamped_sel >= start + self.viewport_height) {
            start = clamped_sel - self.viewport_height + 1;
        }
        const target_vis = start + @as(usize, local_y);
        if (target_vis >= vis) return null;
        return self.visibleNodeIndex(target_vis);
    }

    /// Toggle `expanded` on `nodes[node_idx]` if it is a branch.
    /// Preserves selection on the same node if still visible, or moves selection to `node_idx`
    /// if collapsing hid the previously selected descendant.
    pub fn toggleNode(self: *TreeView, node_idx: usize) bool {
        if (node_idx >= self.nodes.len) return false;
        if (!self.nodes[node_idx].is_branch) return false;

        const prev_selected = self.selectedNodeIndex();
        self.nodes[node_idx].expanded = !self.nodes[node_idx].expanded;

        if (prev_selected) |prev_idx| {
            if (self.nodeToVisibleIndex(prev_idx)) |new_vis| {
                self.selected = new_vis;
            } else if (self.nodeToVisibleIndex(node_idx)) |branch_vis| {
                self.selected = branch_vis;
            }
        }
        self.ensureVisible(self.viewport_height);
        return true;
    }

    /// Find the enclosing parent node index for `node_idx` (nearest preceding node with smaller depth).
    fn findParentIndex(self: *const TreeView, node_idx: usize) ?usize {
        if (node_idx == 0 or node_idx >= self.nodes.len) return null;
        const target_depth = self.nodes[node_idx].depth;
        if (target_depth == 0) return null;
        var i: usize = node_idx;
        while (i > 0) {
            i -= 1;
            if (self.nodes[i].depth < target_depth) {
                return i;
            }
        }
        return null;
    }

    /// Pure keyboard handler for tree navigation, expand/collapse, and leaf activation.
    pub fn handleKey(self: *TreeView, key: Key) Action {
        if (!self.focused) return .none;
        const vis_count = self.visibleCount();
        if (vis_count == 0) return .none;

        if (self.selected >= vis_count) {
            self.selected = vis_count - 1;
        }

        switch (key) {
            .up => {
                if (self.selected > 0) {
                    self.selected -= 1;
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                    return .moved;
                }
                return .none;
            },
            .down => {
                if (self.selected + 1 < vis_count) {
                    self.selected += 1;
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                    return .moved;
                }
                return .none;
            },
            .page_up => {
                const prev = self.selected;
                self.selected -|= self.viewport_height;
                if (self.selected != prev) {
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                    return .moved;
                }
                return .none;
            },
            .page_down => {
                const prev = self.selected;
                self.selected = @min(self.selected + self.viewport_height, vis_count - 1);
                if (self.selected != prev) {
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                    return .moved;
                }
                return .none;
            },
            .home => {
                if (self.selected != 0) {
                    self.selected = 0;
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                    return .moved;
                }
                return .none;
            },
            .end => {
                const last = vis_count - 1;
                if (self.selected != last) {
                    self.selected = last;
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                    return .moved;
                }
                return .none;
            },
            .right => {
                const cur_idx = self.selectedNodeIndex() orelse return .none;
                const cur = &self.nodes[cur_idx];
                if (cur.is_branch) {
                    if (!cur.expanded) {
                        _ = self.toggleNode(cur_idx);
                        self.hovered = null;
                        return .toggled;
                    }
                    if (self.selected + 1 < vis_count) {
                        if (self.visibleNodeIndex(self.selected + 1)) |next_idx| {
                            if (self.nodes[next_idx].depth > cur.depth) {
                                self.selected += 1;
                                self.hovered = null;
                                self.ensureVisible(self.viewport_height);
                                return .moved;
                            }
                        }
                    }
                }
                return .none;
            },
            .left => {
                const cur_idx = self.selectedNodeIndex() orelse return .none;
                const cur = &self.nodes[cur_idx];
                if (cur.is_branch and cur.expanded) {
                    _ = self.toggleNode(cur_idx);
                    self.hovered = null;
                    return .toggled;
                }
                if (self.findParentIndex(cur_idx)) |parent_idx| {
                    if (self.nodeToVisibleIndex(parent_idx)) |parent_vis| {
                        self.selected = parent_vis;
                        self.hovered = null;
                        self.ensureVisible(self.viewport_height);
                        return .moved;
                    }
                }
                return .none;
            },
            .enter => {
                const cur_idx = self.selectedNodeIndex() orelse return .none;
                if (self.nodes[cur_idx].is_branch) {
                    _ = self.toggleNode(cur_idx);
                    self.hovered = null;
                    return .toggled;
                }
                return .activated;
            },
            .char => |c| {
                if (c != ' ') return .none;
                const cur_idx = self.selectedNodeIndex() orelse return .none;
                if (self.nodes[cur_idx].is_branch) {
                    _ = self.toggleNode(cur_idx);
                    self.hovered = null;
                    return .toggled;
                }
                return .activated;
            },
            else => return .none,
        }
    }

    pub fn localWidget(self: *const TreeView) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const TreeView) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const TreeView, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const TreeView) u16 {
        var max_w: usize = 0;
        var hidden_below: ?u16 = null;
        for (self.nodes) |n| {
            if (hidden_below) |d| {
                if (n.depth > d) continue;
                hidden_below = null;
            }
            const guide_cols: usize = @as(usize, n.depth) * 2;
            const prefix = if (n.is_branch)
                (if (n.expanded) self.chevron_expanded else self.chevron_collapsed)
            else
                self.leaf_prefix;
            const prefix_cols: usize = layout.utf8ColumnCount(prefix);
            const icon_cols: usize = layout.utf8ColumnCount(n.icon);
            const label_cols: usize = layout.utf8ColumnCount(n.label);
            const tag_cols: usize = if (n.tag.len > 0) @as(usize, layout.utf8ColumnCount(n.tag)) + 2 else 0;
            max_w = @max(max_w, guide_cols + prefix_cols + icon_cols + label_cols + tag_cols);
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
        }
        return @intCast(@min(max_w, 65535));
    }

    pub fn measureHeight(self: *const TreeView) u16 {
        return @intCast(@min(self.visibleCount(), 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const TreeView = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const TreeView = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
    }

    /// True if `nodes[node_idx]` has a following sibling at `target_depth` before the subtree ends.
    fn hasSiblingAfter(nodes: []const TreeNode, node_idx: usize, target_depth: u16) bool {
        var j = node_idx + 1;
        while (j < nodes.len) : (j += 1) {
            if (nodes[j].depth < target_depth) return false;
            if (nodes[j].depth == target_depth) return true;
        }
        return false;
    }

    /// Check whether the ancestor of `node_idx` at `ancestor_depth` has a following sibling.
    fn ancestorHasSibling(nodes: []const TreeNode, node_idx: usize, ancestor_depth: u16) bool {
        var k = node_idx;
        while (k > 0) {
            k -= 1;
            if (nodes[k].depth == ancestor_depth) {
                return hasSiblingAfter(nodes, k, ancestor_depth);
            }
            if (nodes[k].depth < ancestor_depth) {
                return false;
            }
        }
        return false;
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
        const self: *const TreeView = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0 or self.nodes.len == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const vis_count = self.visibleCount();
        if (vis_count == 0) {
            return commands.toOwnedSlice(allocator);
        }

        const visible_rows: usize = size.h;
        const clamped_sel = @min(self.selected, vis_count - 1);
        var start: usize = self.scroll_offset;
        const max_start = vis_count -| visible_rows;
        if (start > max_start) start = max_start;
        if (clamped_sel < start) {
            start = clamped_sel;
        } else if (clamped_sel >= start + visible_rows) {
            start = clamped_sel - visible_rows + 1;
        }
        const end = @min(start + visible_rows, vis_count);

        var vis_idx: usize = 0;
        var hidden_below: ?u16 = null;
        for (self.nodes, 0..) |n, node_idx| {
            if (hidden_below) |d| {
                if (n.depth > d) continue;
                hidden_below = null;
            }

            if (vis_idx >= start and vis_idx < end) {
                const row: u16 = @intCast(vis_idx - start);
                const is_selected = vis_idx == clamped_sel;
                const is_hovered = if (self.hovered) |h| h == node_idx else false;

                try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = row } });

                // Decide if right-aligned tag fits alongside left content (minimum 1 col left + 1 space gap)
                const tag_cols: usize = if (n.tag.len > 0) layout.utf8ColumnCount(n.tag) else 0;
                const show_tag = tag_cols > 0 and @as(usize, size.w) >= tag_cols + 2;
                const left_budget: usize = if (show_tag) @as(usize, size.w) - tag_cols - 1 else @as(usize, size.w);

                // Build guide string within left_budget
                var guide_buf: std.ArrayListUnmanaged(u8) = .empty;
                var cols_used: usize = 0;

                if (n.depth > 0 and cols_used < left_budget) {
                    var lvl: u16 = 1;
                    while (lvl < n.depth and cols_used < left_budget) : (lvl += 1) {
                        const seg = if (ancestorHasSibling(self.nodes, node_idx, lvl))
                            self.guide_vertical
                        else
                            self.guide_blank;
                        const fit = sliceToCols(seg, left_budget - cols_used);
                        try guide_buf.appendSlice(allocator, fit.slice);
                        cols_used += fit.cols;
                    }
                    if (cols_used < left_budget) {
                        const connector = if (hasSiblingAfter(self.nodes, node_idx, n.depth))
                            self.guide_branch
                        else
                            self.guide_last;
                        const fit = sliceToCols(connector, left_budget - cols_used);
                        try guide_buf.appendSlice(allocator, fit.slice);
                        cols_used += fit.cols;
                    }
                }
                const guide_str = try guide_buf.toOwnedSlice(allocator);

                // Build chevron/prefix + icon + label within remaining left_budget
                var content_buf: std.ArrayListUnmanaged(u8) = .empty;
                const prefix = if (n.is_branch)
                    (if (n.expanded) self.chevron_expanded else self.chevron_collapsed)
                else
                    self.leaf_prefix;

                if (cols_used < left_budget) {
                    const fit = sliceToCols(prefix, left_budget - cols_used);
                    try content_buf.appendSlice(allocator, fit.slice);
                    cols_used += fit.cols;
                }
                if (n.icon.len > 0 and cols_used < left_budget) {
                    const fit = sliceToCols(n.icon, left_budget - cols_used);
                    try content_buf.appendSlice(allocator, fit.slice);
                    cols_used += fit.cols;
                }
                if (n.label.len > 0 and cols_used < left_budget) {
                    const fit = sliceToCols(n.label, left_budget - cols_used);
                    try content_buf.appendSlice(allocator, fit.slice);
                    cols_used += fit.cols;
                }
                const content_str = try content_buf.toOwnedSlice(allocator);

                if (is_selected) {
                    // Emit full row under selected_style so reverse/bg spans cleanly across guides, label, and tag
                    var row_buf: std.ArrayListUnmanaged(u8) = .empty;
                    try row_buf.appendSlice(allocator, guide_str);
                    try row_buf.appendSlice(allocator, content_str);
                    if (show_tag) {
                        const pad = @as(usize, size.w) -| (cols_used + tag_cols);
                        try row_buf.appendNTimes(allocator, ' ', pad);
                        try row_buf.appendSlice(allocator, n.tag);
                    } else if ((self.selected_style.bg != null or self.selected_style.reverse) and cols_used < size.w) {
                        try row_buf.appendNTimes(allocator, ' ', @as(usize, size.w) - cols_used);
                    }
                    try emitStyled(&commands, allocator, try row_buf.toOwnedSlice(allocator), self.selected_style);
                } else {
                    const row_base_style = if (is_hovered and !self.hover_style.isEmpty())
                        self.hover_style
                    else if (n.is_branch and !self.branch_style.isEmpty())
                        self.branch_style
                    else
                        self.style;

                    const g_style = if (is_hovered and !self.hover_style.isEmpty())
                        self.hover_style
                    else
                        self.guide_style;

                    const t_style = if (is_hovered and !self.hover_style.isEmpty())
                        self.hover_style
                    else
                        self.tag_style;

                    try emitStyled(&commands, allocator, guide_str, g_style);
                    try emitStyled(&commands, allocator, content_str, row_base_style);

                    if (show_tag) {
                        const pad = @as(usize, size.w) -| (cols_used + tag_cols);
                        if (pad > 0) {
                            const spaces = try allocator.alloc(u8, pad);
                            @memset(spaces, ' ');
                            try emitStyled(&commands, allocator, spaces, if (is_hovered) self.hover_style else self.style);
                        }
                        try emitStyled(&commands, allocator, n.tag, t_style);
                    } else if (row_base_style.bg != null and cols_used < size.w) {
                        const pad = @as(usize, size.w) - cols_used;
                        const spaces = try allocator.alloc(u8, pad);
                        @memset(spaces, ' ');
                        try emitStyled(&commands, allocator, spaces, row_base_style);
                    }
                }
            }

            vis_idx += 1;
            if (n.is_branch and !n.expanded) {
                hidden_below = n.depth;
            }
            if (vis_idx >= end) break;
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "TreeView visibility rules, expand/collapse, and keyboard navigation" {
    var nodes = [_]TreeNode{
        .{ .label = "src", .depth = 0, .is_branch = true, .expanded = true },
        .{ .label = "widgets", .depth = 1, .is_branch = true, .expanded = false },
        .{ .label = "tree.zig", .depth = 2, .tag = "4.2 KB" },
        .{ .label = "file_picker.zig", .depth = 2, .tag = "8.1 KB" },
        .{ .label = "layout.zig", .depth = 1, .tag = "12 KB" },
        .{ .label = "build.zig", .depth = 0, .tag = "6.5 KB" },
    };

    var tv = TreeView.init(&nodes, .{ .viewport_height = 4 });

    // Initially: src (0), widgets (1), layout.zig (4), build.zig (5) are visible
    try std.testing.expectEqual(@as(usize, 4), tv.visibleCount());
    try std.testing.expectEqual(@as(?usize, 0), tv.selectedNodeIndex());
    try std.testing.expect(tv.isNodeVisible(0));
    try std.testing.expect(tv.isNodeVisible(1));
    try std.testing.expect(!tv.isNodeVisible(2));
    try std.testing.expect(!tv.isNodeVisible(3));
    try std.testing.expect(tv.isNodeVisible(4));
    try std.testing.expect(tv.isNodeVisible(5));

    // Right on expanded branch enters first child (widgets)
    try std.testing.expectEqual(Action.moved, tv.handleKey(.right));
    try std.testing.expectEqual(@as(?usize, 1), tv.selectedNodeIndex());

    // Right on collapsed branch expands it
    try std.testing.expectEqual(Action.toggled, tv.handleKey(.right));
    try std.testing.expect(nodes[1].expanded);
    try std.testing.expectEqual(@as(usize, 6), tv.visibleCount());

    // Down into tree.zig (node 2) and activate with Enter / Space
    try std.testing.expectEqual(Action.moved, tv.handleKey(.down));
    try std.testing.expectEqual(@as(?usize, 2), tv.selectedNodeIndex());
    try std.testing.expectEqual(Action.activated, tv.handleKey(.enter));
    try std.testing.expectEqual(Action.activated, tv.handleKey(.{ .char = ' ' }));

    // Left on leaf jumps to enclosing parent (widgets, node 1)
    try std.testing.expectEqual(Action.moved, tv.handleKey(.left));
    try std.testing.expectEqual(@as(?usize, 1), tv.selectedNodeIndex());

    // Left on expanded branch collapses it
    try std.testing.expectEqual(Action.toggled, tv.handleKey(.left));
    try std.testing.expect(!nodes[1].expanded);
    try std.testing.expectEqual(@as(usize, 4), tv.visibleCount());

    // End / Home / PageDown / PageUp
    try std.testing.expectEqual(Action.moved, tv.handleKey(.end));
    try std.testing.expectEqual(@as(?usize, 5), tv.selectedNodeIndex());
    try std.testing.expectEqual(Action.moved, tv.handleKey(.home));
    try std.testing.expectEqual(@as(?usize, 0), tv.selectedNodeIndex());
}

test "TreeView toggleNode preserves or clamps selection and rowAtLocalY maps accurately" {
    var nodes = [_]TreeNode{
        .{ .label = "root", .depth = 0, .is_branch = true, .expanded = true },
        .{ .label = "sub", .depth = 1, .is_branch = true, .expanded = true },
        .{ .label = "leaf", .depth = 2 },
        .{ .label = "tail", .depth = 0 },
    };

    var tv = TreeView.init(&nodes, .{ .viewport_height = 10 });
    try std.testing.expectEqual(@as(?usize, 0), tv.rowAtLocalY(0));
    try std.testing.expectEqual(@as(?usize, 1), tv.rowAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, 2), tv.rowAtLocalY(2));
    try std.testing.expectEqual(@as(?usize, 3), tv.rowAtLocalY(3));
    try std.testing.expectEqual(@as(?usize, null), tv.rowAtLocalY(4));

    // Select leaf (node 2), then collapse ancestor root (node 0)
    tv.selected = 2;
    try std.testing.expectEqual(@as(?usize, 2), tv.selectedNodeIndex());
    try std.testing.expect(tv.toggleNode(0));
    // Selection should fall back to collapsed ancestor (root = node 0)
    try std.testing.expectEqual(@as(?usize, 0), tv.selectedNodeIndex());
    try std.testing.expectEqual(@as(usize, 2), tv.visibleCount());
    try std.testing.expectEqual(@as(?usize, 3), tv.rowAtLocalY(1));

    // Toggling a leaf returns false
    try std.testing.expect(!tv.toggleNode(3));
    try std.testing.expect(!tv.toggleNode(99));
}

test "TreeView renders guides, chevrons, icons, and right-aligned tags" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var nodes = [_]TreeNode{
        .{ .label = "src", .depth = 0, .is_branch = true, .expanded = true },
        .{ .label = "widgets", .depth = 1, .is_branch = true, .expanded = true },
        .{ .label = "tree.zig", .depth = 2, .icon = "*", .tag = "4 KB" },
        .{ .label = "layout.zig", .depth = 1, .tag = "12 KB" },
    };

    var tv = TreeView.init(&nodes, .{ .viewport_height = 10 });
    const cmds = try tv.localWidget().view(.{ .w = 32, .h = 6 }, arena.allocator());

    var saw_chevron = false;
    var saw_branch_guide = false;
    var saw_vertical_guide = false;
    var saw_last_guide = false;
    var saw_tag = false;

    for (cmds) |cmd| {
        if (cmd == .draw_text) {
            const t = cmd.draw_text.text;
            if (std.mem.indexOf(u8, t, "▾ ") != null) saw_chevron = true;
            if (std.mem.indexOf(u8, t, "├─") != null) saw_branch_guide = true;
            if (std.mem.indexOf(u8, t, "│ ") != null) saw_vertical_guide = true;
            if (std.mem.indexOf(u8, t, "└─") != null) saw_last_guide = true;
            if (std.mem.indexOf(u8, t, "4 KB") != null) saw_tag = true;
        }
    }

    try std.testing.expect(saw_chevron);
    try std.testing.expect(saw_branch_guide);
    try std.testing.expect(saw_vertical_guide);
    try std.testing.expect(saw_last_guide);
    try std.testing.expect(saw_tag);
}

test "TreeView handles empty nodes, deep nesting, and degenerate sizes 0x0..3x3 without leaks" {
    var empty_nodes = [_]TreeNode{};
    var empty_tv = TreeView.init(&empty_nodes, .{});
    try std.testing.expectEqual(@as(usize, 0), empty_tv.visibleCount());
    try std.testing.expectEqual(@as(?usize, null), empty_tv.selectedNodeIndex());
    try std.testing.expectEqual(Action.none, empty_tv.handleKey(.down));

    // Deep nesting (32 levels)
    var deep_nodes: [32]TreeNode = undefined;
    for (&deep_nodes, 0..) |*n, i| {
        n.* = .{
            .label = "deep_node",
            .depth = @intCast(i),
            .is_branch = i < 31,
            .expanded = true,
            .tag = "99 B",
        };
    }
    var deep_tv = TreeView.init(&deep_nodes, .{ .viewport_height = 5 });

    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 10, .h = 4 },
    };

    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        _ = try empty_tv.localWidget().view(sz, arena.allocator());
        _ = try deep_tv.localWidget().view(sz, arena.allocator());
    }
}

test "TreeView setNodes clamps selection/scroll and visibleCount tracks expand/collapse" {
    var initial = [_]TreeNode{
        .{ .label = "a", .depth = 0, .is_branch = true, .expanded = true },
        .{ .label = "a1", .depth = 1 },
        .{ .label = "a2", .depth = 1 },
        .{ .label = "b", .depth = 0, .is_branch = true, .expanded = true },
        .{ .label = "b1", .depth = 1 },
        .{ .label = "b2", .depth = 1 },
    };

    var tv = TreeView.init(&initial, .{ .selected = 5, .hovered = 5, .viewport_height = 2 });
    try std.testing.expectEqual(@as(usize, 6), tv.visibleCount());
    try std.testing.expectEqual(@as(usize, 5), tv.selected);
    try std.testing.expectEqual(@as(usize, 4), tv.scroll_offset);

    // Collapse first branch and verify visibleCount drops accordingly
    try std.testing.expect(tv.toggleNode(0));
    try std.testing.expectEqual(@as(usize, 4), tv.visibleCount());

    // Expand first branch again and verify visibleCount restores
    try std.testing.expect(tv.toggleNode(0));
    try std.testing.expectEqual(@as(usize, 6), tv.visibleCount());

    // Rebind to a shorter slice where one branch is collapsed (only 2 visible rows)
    var shorter = [_]TreeNode{
        .{ .label = "root", .depth = 0, .is_branch = true, .expanded = false },
        .{ .label = "hidden_child", .depth = 1 },
        .{ .label = "sibling", .depth = 0 },
    };
    tv.setNodes(&shorter);
    try std.testing.expectEqual(@as(usize, 2), tv.visibleCount());
    try std.testing.expectEqual(@as(usize, 1), tv.selected);
    try std.testing.expectEqual(@as(usize, 0), tv.scroll_offset);
    try std.testing.expectEqual(@as(?usize, null), tv.hovered);

    // Expanding root after setNodes updates visibleCount
    try std.testing.expect(tv.toggleNode(0));
    try std.testing.expectEqual(@as(usize, 3), tv.visibleCount());

    // Rebind to an empty slice resets selected and scroll_offset to 0
    var empty = [_]TreeNode{};
    tv.setNodes(&empty);
    try std.testing.expectEqual(@as(usize, 0), tv.visibleCount());
    try std.testing.expectEqual(@as(usize, 0), tv.selected);
    try std.testing.expectEqual(@as(usize, 0), tv.scroll_offset);
    try std.testing.expectEqual(@as(?usize, null), tv.selectedNodeIndex());
}
