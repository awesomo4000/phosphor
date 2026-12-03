const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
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

/// A single directory or file entry displayed by `FilePicker`.
pub const FileEntry = struct {
    name: []u8,
    is_dir: bool,
    size: u64 = 0,
};

/// Action returned by `FilePicker.handleKey` and `FilePicker.clickRow`.
pub const Action = union(enum) {
    none,
    navigated,
    selected_file: []const u8,
    cancelled,
};

/// Format a byte count into a human-readable string (e.g. `"42 B"`, `"1.4 KB"`, `"3.2 MB"`).
pub fn formatSize(size: u64, buf: []u8) []const u8 {
    if (size < 1024) {
        return std.fmt.bufPrint(buf, "{d} B", .{size}) catch "";
    }
    const fsize: f64 = @floatFromInt(size);
    if (size < 1024 * 1024) {
        return std.fmt.bufPrint(buf, "{d:.1} KB", .{fsize / 1024.0}) catch "";
    }
    if (size < 1024 * 1024 * 1024) {
        return std.fmt.bufPrint(buf, "{d:.1} MB", .{fsize / (1024.0 * 1024.0)}) catch "";
    }
    return std.fmt.bufPrint(buf, "{d:.1} GB", .{fsize / (1024.0 * 1024.0 * 1024.0)}) catch "";
}

/// Interactive filesystem Open/Save browser widget backed by `std.Io.Dir`.
pub const FilePicker = struct {
    pub const Options = struct {
        extension_filter: ?[]const u8 = null,
        show_hidden: bool = false,
        viewport_height: usize = 12,
        focused: bool = true,
        dir_icon: []const u8 = "▸ ",
        file_icon: []const u8 = "  ",
        empty_text: []const u8 = "(empty)",
        header_style: Style = .{ .bold = true },
        style: Style = .{},
        dir_style: Style = .{ .bold = true },
        size_style: Style = .{ .dim = true },
        selected_style: Style = .{ .bold = true, .reverse = true },
        hover_style: Style = .{},
        empty_style: Style = .{ .dim = true },
    };

    allocator: Allocator,
    io: Io,
    dir_path: []u8,
    entries: std.ArrayListUnmanaged(FileEntry) = .empty,
    /// Owned buffer for the most recently returned `Action.selected_file` path.
    last_selected_path: ?[]u8 = null,
    selected: usize = 0,
    hovered: ?usize = null,
    scroll_offset: usize = 0,
    viewport_height: usize = 12,
    focused: bool = true,
    extension_filter: ?[]const u8 = null,
    show_hidden: bool = false,
    dir_icon: []const u8 = "▸ ",
    file_icon: []const u8 = "  ",
    empty_text: []const u8 = "(empty)",
    header_style: Style = .{ .bold = true },
    style: Style = .{},
    dir_style: Style = .{ .bold = true },
    size_style: Style = .{ .dim = true },
    selected_style: Style = .{ .bold = true, .reverse = true },
    hover_style: Style = .{},
    empty_style: Style = .{ .dim = true },

    pub fn init(allocator: Allocator, io: Io, initial_path: []const u8, opts: Options) !FilePicker {
        const resolved = resolvePath(allocator, io, initial_path) catch try allocator.dupe(u8, initial_path);
        var self = FilePicker{
            .allocator = allocator,
            .io = io,
            .dir_path = resolved,
            .viewport_height = @max(opts.viewport_height, 1),
            .focused = opts.focused,
            .extension_filter = opts.extension_filter,
            .show_hidden = opts.show_hidden,
            .dir_icon = opts.dir_icon,
            .file_icon = opts.file_icon,
            .empty_text = opts.empty_text,
            .header_style = opts.header_style,
            .style = opts.style,
            .dir_style = opts.dir_style,
            .size_style = opts.size_style,
            .selected_style = opts.selected_style,
            .hover_style = opts.hover_style,
            .empty_style = opts.empty_style,
        };
        errdefer self.deinit();
        try self.refresh();
        return self;
    }

    pub fn deinit(self: *FilePicker) void {
        self.clearEntries();
        self.entries.deinit(self.allocator);
        if (self.last_selected_path) |p| {
            self.allocator.free(p);
            self.last_selected_path = null;
        }
        self.allocator.free(self.dir_path);
    }

    fn clearEntries(self: *FilePicker) void {
        for (self.entries.items) |entry| {
            self.allocator.free(entry.name);
        }
        self.entries.clearRetainingCapacity();
    }

    fn resolvePath(allocator: Allocator, io: Io, path: []const u8) ![]u8 {
        const raw = try Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
        defer allocator.free(raw);
        const trimmed = if (raw.len > 1) std.mem.trimEnd(u8, raw, "/") else raw;
        return allocator.dupe(u8, if (trimmed.len == 0) "/" else trimmed);
    }

    fn isRootPath(path: []const u8) bool {
        return std.fs.path.dirname(path) == null;
    }

    /// Re-read the current directory, applying `show_hidden` and `extension_filter`,
    /// and sort directories first (alphabetically) followed by files (alphabetically).
    pub fn refresh(self: *FilePicker) !void {
        self.clearEntries();

        if (!isRootPath(self.dir_path)) {
            const dotdot = try self.allocator.dupe(u8, "..");
            errdefer self.allocator.free(dotdot);
            try self.entries.append(self.allocator, .{
                .name = dotdot,
                .is_dir = true,
                .size = 0,
            });
        }

        var dir = try Io.Dir.cwd().openDir(self.io, self.dir_path, .{ .iterate = true });
        defer dir.close(self.io);

        var iter = dir.iterate();
        while (try iter.next(self.io)) |entry| {
            if (!self.show_hidden and entry.name.len > 0 and entry.name[0] == '.') {
                continue;
            }
            const is_dir = entry.kind == .directory;
            if (!is_dir) {
                if (self.extension_filter) |ext| {
                    if (ext.len > 0 and !std.mem.endsWith(u8, entry.name, ext)) {
                        continue;
                    }
                }
            }
            const file_size: u64 = if (!is_dir) blk: {
                const st = dir.statFile(self.io, entry.name, .{}) catch break :blk 0;
                break :blk st.size;
            } else 0;

            const name_copy = try self.allocator.dupe(u8, entry.name);
            errdefer self.allocator.free(name_copy);
            try self.entries.append(self.allocator, .{
                .name = name_copy,
                .is_dir = is_dir,
                .size = file_size,
            });
        }

        std.mem.sort(FileEntry, self.entries.items, {}, struct {
            fn lessThan(_: void, a: FileEntry, b: FileEntry) bool {
                const a_parent = std.mem.eql(u8, a.name, "..");
                const b_parent = std.mem.eql(u8, b.name, "..");
                if (a_parent != b_parent) return a_parent;
                if (a.is_dir != b.is_dir) return a.is_dir;
                return std.mem.order(u8, a.name, b.name) == .lt;
            }
        }.lessThan);

        if (self.entries.items.len == 0) {
            self.selected = 0;
            self.scroll_offset = 0;
        } else if (self.selected >= self.entries.items.len) {
            self.selected = self.entries.items.len - 1;
        }
        self.hovered = null;
        self.ensureVisible(self.viewport_height);
    }

    /// Navigate into `new_path` and refresh the listing.
    pub fn navigateTo(self: *FilePicker, new_path: []const u8) !void {
        const resolved = resolvePath(self.allocator, self.io, new_path) catch try self.allocator.dupe(u8, new_path);
        const old_path = self.dir_path;
        self.dir_path = resolved;
        self.selected = 0;
        self.scroll_offset = 0;
        self.hovered = null;
        self.refresh() catch |err| {
            self.allocator.free(self.dir_path);
            self.dir_path = old_path;
            return err;
        };
        self.allocator.free(old_path);
    }

    /// Navigate to the parent directory if not already at filesystem root.
    pub fn navigateUp(self: *FilePicker) !bool {
        const parent = std.fs.path.dirname(self.dir_path) orelse return false;
        const parent_copy = try self.allocator.dupe(u8, parent);
        defer self.allocator.free(parent_copy);
        try self.navigateTo(parent_copy);
        return true;
    }

    pub fn currentDir(self: *const FilePicker) []const u8 {
        return self.dir_path;
    }

    pub fn selectedEntry(self: *const FilePicker) ?*const FileEntry {
        if (self.entries.items.len == 0 or self.selected >= self.entries.items.len) return null;
        return &self.entries.items[self.selected];
    }

    pub fn ensureVisible(self: *FilePicker, visible_rows: usize) void {
        const count = self.entries.items.len;
        if (count == 0) {
            self.selected = 0;
            self.scroll_offset = 0;
            return;
        }
        if (self.selected >= count) {
            self.selected = count - 1;
        }
        if (visible_rows == 0) {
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

    pub fn setViewportHeight(self: *FilePicker, rows: usize) void {
        // Reserve 1 row for the breadcrumb header when rows > 1
        self.viewport_height = @max(rows -| 1, 1);
        self.ensureVisible(self.viewport_height);
    }

    /// Map a widget-local Y coordinate to an index in `self.entries.items`.
    /// Row 0 is the breadcrumb header and returns `null`.
    pub fn rowAtLocalY(self: *const FilePicker, local_y: u16) ?usize {
        if (local_y == 0 or self.entries.items.len == 0) return null;
        const count = self.entries.items.len;
        const clamped_sel = @min(self.selected, count - 1);
        var start = self.scroll_offset;
        const max_start = count -| self.viewport_height;
        if (start > max_start) start = max_start;
        if (clamped_sel < start) {
            start = clamped_sel;
        } else if (clamped_sel >= start + self.viewport_height) {
            start = clamped_sel - self.viewport_height + 1;
        }
        const idx = start + @as(usize, local_y - 1);
        if (idx >= count) return null;
        return idx;
    }

    fn activateSelected(self: *FilePicker) !Action {
        if (self.entries.items.len == 0 or self.selected >= self.entries.items.len) {
            return .none;
        }
        const entry = self.entries.items[self.selected];
        if (std.mem.eql(u8, entry.name, "..")) {
            return if (try self.navigateUp()) .navigated else .none;
        }
        const joined = try std.fs.path.join(self.allocator, &.{ self.dir_path, entry.name });
        if (entry.is_dir) {
            defer self.allocator.free(joined);
            try self.navigateTo(joined);
            return .navigated;
        }
        if (self.last_selected_path) |old| {
            self.allocator.free(old);
        }
        self.last_selected_path = joined;
        return .{ .selected_file = joined };
    }

    /// Handle a HitMap click at widget-local `local_y`: selects and activates that row.
    pub fn clickRow(self: *FilePicker, local_y: u16) !Action {
        const idx = self.rowAtLocalY(local_y) orelse return .none;
        self.selected = idx;
        self.hovered = null;
        self.ensureVisible(self.viewport_height);
        return self.activateSelected();
    }

    /// Keyboard handler: Up/Down/PageUp/PageDown/Home/End navigate, Enter opens dir or selects file,
    /// Backspace/Left goes to parent directory, Escape cancels, and `.` toggles hidden files.
    pub fn handleKey(self: *FilePicker, key: Key) !Action {
        if (!self.focused) return .none;

        switch (key) {
            .escape => return .cancelled,
            .backspace, .left => {
                return if (try self.navigateUp()) .navigated else .none;
            },
            .char => |c| {
                if (c == '.') {
                    self.show_hidden = !self.show_hidden;
                    self.selected = 0;
                    self.scroll_offset = 0;
                    try self.refresh();
                    return .navigated;
                }
                return .none;
            },
            .up => {
                if (self.entries.items.len == 0) return .none;
                if (self.selected > 0) {
                    self.selected -= 1;
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                }
                return .none;
            },
            .down => {
                if (self.entries.items.len == 0) return .none;
                if (self.selected + 1 < self.entries.items.len) {
                    self.selected += 1;
                    self.hovered = null;
                    self.ensureVisible(self.viewport_height);
                }
                return .none;
            },
            .page_up => {
                if (self.entries.items.len == 0) return .none;
                self.selected -|= self.viewport_height;
                self.hovered = null;
                self.ensureVisible(self.viewport_height);
                return .none;
            },
            .page_down => {
                if (self.entries.items.len == 0) return .none;
                self.selected = @min(self.selected + self.viewport_height, self.entries.items.len - 1);
                self.hovered = null;
                self.ensureVisible(self.viewport_height);
                return .none;
            },
            .home => {
                if (self.entries.items.len == 0) return .none;
                self.selected = 0;
                self.hovered = null;
                self.ensureVisible(self.viewport_height);
                return .none;
            },
            .end => {
                if (self.entries.items.len == 0) return .none;
                self.selected = self.entries.items.len - 1;
                self.hovered = null;
                self.ensureVisible(self.viewport_height);
                return .none;
            },
            .enter => return self.activateSelected(),
            else => return .none,
        }
    }

    pub fn localWidget(self: *const FilePicker) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    pub fn node(self: *const FilePicker) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const FilePicker, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn measureWidth(self: *const FilePicker) u16 {
        var max_w: usize = layout.utf8ColumnCount(self.dir_path);
        const icon_w = @max(layout.utf8ColumnCount(self.dir_icon), layout.utf8ColumnCount(self.file_icon));
        var sz_buf: [32]u8 = undefined;
        for (self.entries.items) |entry| {
            const name_w: usize = layout.utf8ColumnCount(entry.name);
            const size_w: usize = if (!entry.is_dir)
                @as(usize, layout.utf8ColumnCount(formatSize(entry.size, &sz_buf))) + 2
            else
                0;
            max_w = @max(max_w, @as(usize, icon_w) + name_w + size_w);
        }
        return @intCast(@min(max_w, 65535));
    }

    pub fn measureHeight(self: *const FilePicker) u16 {
        // 1 breadcrumb header row + at least 1 row for entries/empty state
        return @intCast(@min(1 + @max(self.entries.items.len, 1), 65535));
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const FilePicker = @ptrCast(@alignCast(ptr));
        return self.measureWidth();
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const FilePicker = @ptrCast(@alignCast(ptr));
        return self.measureHeight();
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

    /// Format breadcrumb path to fit within `max_cols`, keeping the trailing directory visible.
    fn formatBreadcrumb(path: []const u8, max_cols: usize, allocator: Allocator) ![]const u8 {
        if (max_cols == 0) return "";
        const total_cols: usize = layout.utf8ColumnCount(path);
        if (total_cols <= max_cols) return path;
        if (max_cols == 1) return "…";

        // Skip leading codepoints so the last (max_cols - 1) codepoints fit after "…"
        const skip_cols = total_cols - (max_cols - 1);
        var bytes: usize = 0;
        var skipped: usize = 0;
        while (bytes < path.len and skipped < skip_cols) {
            const cp_len = std.unicode.utf8ByteSequenceLength(path[bytes]) catch 1;
            if (bytes + cp_len > path.len) break;
            bytes += cp_len;
            skipped += 1;
        }
        return std.fmt.allocPrint(allocator, "…{s}", .{path[bytes..]});
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *const FilePicker = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayListUnmanaged(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        if (size.w == 0 or size.h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        // Row 0: Breadcrumbs header (`dir_path`)
        try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
        const crumb = try formatBreadcrumb(self.dir_path, size.w, allocator);
        try emitStyled(&commands, allocator, crumb, self.header_style);

        const list_h: usize = size.h -| 1;
        if (list_h == 0) {
            return commands.toOwnedSlice(allocator);
        }

        if (self.entries.items.len == 0) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 1 } });
            const fit = sliceToCols(self.empty_text, size.w);
            try emitStyled(&commands, allocator, fit.slice, self.empty_style);
            return commands.toOwnedSlice(allocator);
        }

        const count = self.entries.items.len;
        const clamped_sel = @min(self.selected, count - 1);
        var start: usize = self.scroll_offset;
        const max_start = count -| list_h;
        if (start > max_start) start = max_start;
        if (clamped_sel < start) {
            start = clamped_sel;
        } else if (clamped_sel >= start + list_h) {
            start = clamped_sel - list_h + 1;
        }
        const end = @min(start + list_h, count);

        var sz_buf: [32]u8 = undefined;
        for (start..end, 0..) |idx, row| {
            const entry = self.entries.items[idx];
            const is_selected = idx == clamped_sel;
            const is_hovered = if (self.hovered) |h| h == idx else false;
            const y: u16 = @intCast(1 + row);

            try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = y } });

            const size_text = if (!entry.is_dir) formatSize(entry.size, &sz_buf) else "";
            const size_cols: usize = if (size_text.len > 0) layout.utf8ColumnCount(size_text) else 0;
            const show_size = size_cols > 0 and @as(usize, size.w) >= size_cols + 2;
            const left_budget: usize = if (show_size) @as(usize, size.w) - size_cols - 1 else @as(usize, size.w);

            var left_buf: std.ArrayListUnmanaged(u8) = .empty;
            var cols_used: usize = 0;

            const icon = if (entry.is_dir) self.dir_icon else self.file_icon;
            if (icon.len > 0 and cols_used < left_budget) {
                const fit = sliceToCols(icon, left_budget - cols_used);
                try left_buf.appendSlice(allocator, fit.slice);
                cols_used += fit.cols;
            }
            if (entry.name.len > 0 and cols_used < left_budget) {
                const fit = sliceToCols(entry.name, left_budget - cols_used);
                try left_buf.appendSlice(allocator, fit.slice);
                cols_used += fit.cols;
            }
            const left_str = try left_buf.toOwnedSlice(allocator);

            if (is_selected) {
                var row_buf: std.ArrayListUnmanaged(u8) = .empty;
                try row_buf.appendSlice(allocator, left_str);
                if (show_size) {
                    const pad = @as(usize, size.w) -| (cols_used + size_cols);
                    try row_buf.appendNTimes(allocator, ' ', pad);
                    try row_buf.appendSlice(allocator, size_text);
                } else if ((self.selected_style.bg != null or self.selected_style.reverse) and cols_used < size.w) {
                    try row_buf.appendNTimes(allocator, ' ', @as(usize, size.w) - cols_used);
                }
                try emitStyled(&commands, allocator, try row_buf.toOwnedSlice(allocator), self.selected_style);
            } else {
                const base_style = if (is_hovered and !self.hover_style.isEmpty())
                    self.hover_style
                else if (entry.is_dir and !self.dir_style.isEmpty())
                    self.dir_style
                else
                    self.style;

                const s_style = if (is_hovered and !self.hover_style.isEmpty())
                    self.hover_style
                else
                    self.size_style;

                try emitStyled(&commands, allocator, left_str, base_style);

                if (show_size) {
                    const pad = @as(usize, size.w) -| (cols_used + size_cols);
                    if (pad > 0) {
                        const spaces = try allocator.alloc(u8, pad);
                        @memset(spaces, ' ');
                        try emitStyled(&commands, allocator, spaces, if (is_hovered) self.hover_style else self.style);
                    }
                    const owned_size = try allocator.dupe(u8, size_text);
                    try emitStyled(&commands, allocator, owned_size, s_style);
                } else if (base_style.bg != null and cols_used < size.w) {
                    const pad = @as(usize, size.w) - cols_used;
                    const spaces = try allocator.alloc(u8, pad);
                    @memset(spaces, ' ');
                    try emitStyled(&commands, allocator, spaces, base_style);
                }
            }
        }

        return commands.toOwnedSlice(allocator);
    }
};

// ─────────────────────────────────────────────────────────────
// Tests
// ─────────────────────────────────────────────────────────────

test "formatSize formats bytes, KB, MB, and GB cleanly" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0 B", formatSize(0, &buf));
    try std.testing.expectEqualStrings("42 B", formatSize(42, &buf));
    try std.testing.expectEqualStrings("1.4 KB", formatSize(1434, &buf));
    try std.testing.expectEqualStrings("3.2 MB", formatSize(3_355_443, &buf));
    try std.testing.expectEqualStrings("1.0 GB", formatSize(1024 * 1024 * 1024, &buf));
}

test "FilePicker lists dirs first, filters extensions, toggles hidden, navigates, and selects files" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "alpha_dir");
    try tmp.dir.createDirPath(io, "zeta_dir");
    try tmp.dir.createDirPath(io, ".hidden_dir");

    {
        const f1 = try tmp.dir.createFile(io, "main.zig", .{ .truncate = true });
        defer f1.close(io);
        try f1.writeStreamingAll(io, "const std = @import(\"std\");\n");
    }
    {
        const f2 = try tmp.dir.createFile(io, "notes.txt", .{ .truncate = true });
        defer f2.close(io);
        try f2.writeStreamingAll(io, "hello world");
    }
    {
        const f3 = try tmp.dir.createFile(io, ".secret.zig", .{ .truncate = true });
        defer f3.close(io);
        try f3.writeStreamingAll(io, "secret");
    }
    {
        var sub = try tmp.dir.openDir(io, "alpha_dir", .{});
        defer sub.close(io);
        const f4 = try sub.createFile(io, "nested.zig", .{ .truncate = true });
        defer f4.close(io);
        try f4.writeStreamingAll(io, "pub const x = 1;");
    }

    const tmp_path = try tmp.dir.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(tmp_path);

    var fp = try FilePicker.init(std.testing.allocator, io, tmp_path, .{
        .extension_filter = ".zig",
        .show_hidden = false,
        .viewport_height = 8,
    });
    defer fp.deinit();

    // Expect: "..", "alpha_dir", "zeta_dir", "main.zig" (notes.txt filtered out, hidden excluded)
    try std.testing.expectEqual(@as(usize, 4), fp.entries.items.len);
    try std.testing.expectEqualStrings("..", fp.entries.items[0].name);
    try std.testing.expect(fp.entries.items[0].is_dir);
    try std.testing.expectEqualStrings("alpha_dir", fp.entries.items[1].name);
    try std.testing.expect(fp.entries.items[1].is_dir);
    try std.testing.expectEqualStrings("zeta_dir", fp.entries.items[2].name);
    try std.testing.expect(fp.entries.items[2].is_dir);
    try std.testing.expectEqualStrings("main.zig", fp.entries.items[3].name);
    try std.testing.expect(!fp.entries.items[3].is_dir);
    try std.testing.expect(fp.entries.items[3].size > 0);

    // Toggle hidden files with '.'
    try std.testing.expectEqual(Action.navigated, try fp.handleKey(.{ .char = '.' }));
    // Now includes ".hidden_dir" and ".secret.zig" -> 6 entries
    try std.testing.expectEqual(@as(usize, 6), fp.entries.items.len);
    // Toggle hidden back off
    try std.testing.expectEqual(Action.navigated, try fp.handleKey(.{ .char = '.' }));
    try std.testing.expectEqual(@as(usize, 4), fp.entries.items.len);

    // Navigate down to alpha_dir and press Enter
    _ = try fp.handleKey(.down);
    try std.testing.expectEqual(Action.navigated, try fp.handleKey(.enter));
    // Inside alpha_dir: ".." and "nested.zig"
    try std.testing.expectEqual(@as(usize, 2), fp.entries.items.len);
    try std.testing.expectEqualStrings("nested.zig", fp.entries.items[1].name);

    // Click row 2 (y=0 is header, y=1 is "..", y=2 is "nested.zig")
    try std.testing.expectEqual(@as(?usize, null), fp.rowAtLocalY(0));
    try std.testing.expectEqual(@as(?usize, 0), fp.rowAtLocalY(1));
    try std.testing.expectEqual(@as(?usize, 1), fp.rowAtLocalY(2));
    const click_act = try fp.clickRow(2);
    switch (click_act) {
        .selected_file => |p| try std.testing.expect(std.mem.endsWith(u8, p, "nested.zig")),
        else => return error.TestUnexpectedResult,
    }

    // Backspace goes back to parent (tmp_path)
    try std.testing.expectEqual(Action.navigated, try fp.handleKey(.backspace));
    try std.testing.expectEqualStrings(tmp_path, fp.currentDir());

    // Escape cancels
    try std.testing.expectEqual(Action.cancelled, try fp.handleKey(.escape));
}

test "FilePicker renders breadcrumb, icons, sizes, and handles 0x0..3x3 without leaks" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "sub");
    {
        const f = try tmp.dir.createFile(io, "demo.zig", .{ .truncate = true });
        defer f.close(io);
        try f.writeStreamingAll(io, "pub fn main() void {}\n");
    }

    const tmp_path = try tmp.dir.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(tmp_path);

    var fp = try FilePicker.init(std.testing.allocator, io, tmp_path, .{});
    defer fp.deinit();

    // Render normal size
    {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const cmds = try fp.localWidget().view(.{ .w = 40, .h = 6 }, arena.allocator());

        var saw_dir_icon = false;
        var saw_file = false;
        var saw_bytes = false;
        for (cmds) |cmd| {
            if (cmd == .draw_text) {
                const t = cmd.draw_text.text;
                if (std.mem.indexOf(u8, t, "▸ ") != null) saw_dir_icon = true;
                if (std.mem.indexOf(u8, t, "demo.zig") != null) saw_file = true;
                if (std.mem.indexOf(u8, t, " B") != null) saw_bytes = true;
            }
        }
        try std.testing.expect(saw_dir_icon);
        try std.testing.expect(saw_file);
        try std.testing.expect(saw_bytes);
    }

    // Degenerate sizes 0x0..3x3
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
    };
    for (sizes) |sz| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        _ = try fp.localWidget().view(sz, arena.allocator());
    }
}
