//! Tier-2 Composable Sub-Cell Pixel `Plot` Widget (C3 + C5).
//!
//! Follows Phosphor's "Labels in cells, marks in pixels" architecture:
//! - Crisp cell gutters for title, legend, Y/X tick labels, axis borders,
//!   dim grid lines, reference rule labels, and interactive crosshair readout.
//! - Sub-cell pixel rasterization of `.area`, `.line` (linear or step),
//!   `.scatter`, `.rule_y`, and `.rule_x` layers onto a reusable `gfx.Surface`
//!   with built-in per-pixel-column M4 min/max decimation for large series.
//! - Swappable across all 5 `gfx.Encoder`s (`braille`, `half_block`,
//!   `quadrant`, `shade`, `ascii`).
//! - Pure Elm-style interaction helpers (`hitTest`, `zoomX`, `panX`) driven by
//!   the `PlotLayout` cached on each render.

const std = @import("std");
const Allocator = std.mem.Allocator;

const surface_mod = @import("../gfx/surface.zig");
const encoders_mod = @import("../gfx/encoders.zig");
const gradient_mod = @import("../gradient.zig");
const layout = @import("../layout.zig");
const render_commands = @import("../render_commands.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
pub const Encoder = encoders_mod.Encoder;
pub const encodeToCommands = encoders_mod.encodeToCommands;
pub const Rgb = gradient_mod.Rgb;
pub const LayoutNode = layout.LayoutNode;
pub const LocalWidgetVTable = layout.LocalWidgetVTable;
pub const Rect = layout.Rect;
pub const Size = layout.Size;
pub const Sizing = layout.Sizing;
pub const DrawCommand = render_commands.DrawCommand;
pub const Style = render_commands.Style;
pub const StyleColor = render_commands.StyleColor;

/// Borrowed view of `(x, y)` series data. Never copies underlying slices.
pub const PlotSeries = struct {
    name: []const u8,
    xs: ?[]const f64 = null,
    ys: []const f64,
    color: Rgb,
    visible: bool = true,

    /// Number of valid addressable points (`min(xs.len, ys.len)` when `xs != null`).
    pub inline fn len(self: PlotSeries) usize {
        return if (self.xs) |xs| @min(xs.len, self.ys.len) else self.ys.len;
    }

    /// X coordinate at `idx` (implicit `0, 1, 2, ...` when `xs == null`).
    pub inline fn xAt(self: PlotSeries, idx: usize) f64 {
        return if (self.xs) |xs| xs[idx] else @as(f64, @floatFromInt(idx));
    }

    /// Y coordinate at `idx`.
    pub inline fn yAt(self: PlotSeries, idx: usize) f64 {
        return self.ys[idx];
    }
};

/// Composable data/reference layer rendered inside a `Plot`.
pub const Layer = union(enum) {
    line: struct {
        series: PlotSeries,
        step: bool = false,
    },
    area: struct {
        series: PlotSeries,
        fill_alpha: f32 = 0.35,
    },
    scatter: struct {
        series: PlotSeries,
    },
    rule_y: struct {
        value: f64,
        color: Rgb,
        label: ?[]const u8 = null,
    },
    rule_x: struct {
        value: f64,
        color: Rgb,
        label: ?[]const u8 = null,
    },

    pub fn seriesOf(self: Layer) ?PlotSeries {
        return switch (self) {
            .line => |l| l.series,
            .area => |a| a.series,
            .scatter => |s| s.series,
            .rule_y, .rule_x => null,
        };
    }
};

/// Result of hit-testing a local cell coordinate against a rendered `Plot`.
pub const Hover = struct {
    cell_x: u16,
    cell_y: u16,
    data_x: f64,
    data_y: f64,
    nearest_series: ?usize,
    nearest_index: ?usize,
    nearest_y: f64,
};

/// Cached plot-area rectangle and resolved data domains from the most recent render.
pub const PlotLayout = struct {
    plot_rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    x_domain: [2]f64 = .{ 0.0, 1.0 },
    y_domain: [2]f64 = .{ 0.0, 1.0 },
};

/// A single axis tick with its data value and formatted cell label.
pub const Tick = struct {
    value: f64,
    label: []const u8,
};

const MAX_TICKS: usize = 32;

const Axis = enum { x, y };

const TickList = struct {
    items: [MAX_TICKS]Tick = undefined,
    len: usize = 0,

    fn slice(self: *const TickList) []const Tick {
        return self.items[0..self.len];
    }
};

const ColumnBucket = struct {
    count: usize = 0,
    first_y: i32 = 0,
    min_y: i32 = 0,
    max_y: i32 = 0,
    last_y: i32 = 0,
    gap_before: bool = false,
};

/// Tier-2 composable sub-cell pixel `Plot` widget.
pub const Plot = struct {
    surface: Surface,
    encoder: Encoder = .braille,
    title: ?[]const u8 = null,
    layers: []const Layer = &.{},
    x_domain: ?[2]f64 = null,
    y_domain: ?[2]f64 = null,
    show_grid: bool = true,
    show_legend: bool = true,
    hover: ?Hover = null,
    last_layout: PlotLayout = .{},

    // Styling options
    title_style: Style = .{ .bold = true },
    axis_style: Style = .{ .dim = true },
    grid_style: Style = .{ .fg = .{ .rgb = 0x4A5260 }, .dim = true },
    label_style: Style = .{ .dim = true },
    legend_style: Style = .{},
    crosshair_style: Style = .{ .fg = .{ .rgb = 0x8899AA }, .dim = true },
    readout_style: Style = .{
        .fg = .{ .rgb = 0xE6EDF3 },
        .bg = .{ .rgb = 0x1E222A },
        .bold = true,
    },

    // Reusable internal buffer for formatted tick/readout strings so returned
    // `[]DrawCommand` slices require only `allocator.free(cmds)` (zero leaks).
    label_buf: [4096]u8 = undefined,
    label_len: usize = 0,

    pub const Options = struct {
        encoder: Encoder = .braille,
        title: ?[]const u8 = null,
        layers: []const Layer = &.{},
        x_domain: ?[2]f64 = null,
        y_domain: ?[2]f64 = null,
        show_grid: bool = true,
        show_legend: bool = true,
        hover: ?Hover = null,
        title_style: Style = .{ .bold = true },
        axis_style: Style = .{ .dim = true },
        grid_style: Style = .{ .fg = .{ .rgb = 0x4A5260 }, .dim = true },
        label_style: Style = .{ .dim = true },
        legend_style: Style = .{},
        crosshair_style: Style = .{ .fg = .{ .rgb = 0x8899AA }, .dim = true },
        readout_style: Style = .{
            .fg = .{ .rgb = 0xE6EDF3 },
            .bg = .{ .rgb = 0x1E222A },
            .bold = true,
        },
    };

    pub fn init(allocator: Allocator, opts: Options) Plot {
        return .{
            .surface = Surface.init(allocator),
            .encoder = opts.encoder,
            .title = opts.title,
            .layers = opts.layers,
            .x_domain = opts.x_domain,
            .y_domain = opts.y_domain,
            .show_grid = opts.show_grid,
            .show_legend = opts.show_legend,
            .hover = opts.hover,
            .title_style = opts.title_style,
            .axis_style = opts.axis_style,
            .grid_style = opts.grid_style,
            .label_style = opts.label_style,
            .legend_style = opts.legend_style,
            .crosshair_style = opts.crosshair_style,
            .readout_style = opts.readout_style,
        };
    }

    pub fn deinit(self: *Plot) void {
        self.surface.deinit();
    }

    pub fn nextEncoder(self: *Plot) void {
        self.encoder = self.encoder.next();
    }

    pub fn prevEncoder(self: *Plot) void {
        self.encoder = self.encoder.prev();
    }

    /// Map a local cell coordinate `(local_x, local_y)` into data space using
    /// `self.last_layout`, snapping to the nearest visible data point across layers.
    pub fn hitTest(self: *const Plot, local_x: u16, local_y: u16) ?Hover {
        const pr = self.last_layout.plot_rect;
        if (pr.w == 0 or pr.h == 0) return null;
        if (local_x < pr.x or local_x >= pr.right()) return null;
        if (local_y < pr.y or local_y >= pr.bottom()) return null;

        const x_dom = self.last_layout.x_domain;
        const y_dom = self.last_layout.y_domain;
        const x_span = x_dom[1] - x_dom[0];
        const y_span = y_dom[1] - y_dom[0];
        if (!std.math.isFinite(x_span) or !std.math.isFinite(y_span) or x_span <= 0.0 or y_span <= 0.0) {
            return null;
        }

        const tx: f64 = if (pr.w <= 1)
            0.5
        else
            @as(f64, @floatFromInt(local_x - pr.x)) / @as(f64, @floatFromInt(pr.w - 1));
        const ty: f64 = if (pr.h <= 1)
            0.5
        else
            @as(f64, @floatFromInt(local_y - pr.y)) / @as(f64, @floatFromInt(pr.h - 1));

        const data_x = x_dom[0] + tx * x_span;
        const data_y = y_dom[1] - ty * y_span;

        var best_series: ?usize = null;
        var best_index: ?usize = null;
        var best_y: f64 = data_y;
        var best_dist_sq: f64 = std.math.inf(f64);

        const inv_x_span = 1.0 / x_span;
        const inv_y_span = 1.0 / y_span;

        for (self.layers, 0..) |layer, layer_idx| {
            const s = layer.seriesOf() orelse continue;
            if (!s.visible) continue;
            const n = s.len();
            if (n == 0) continue;

            if (isMonotonicX(s, n)) {
                // Binary search near `data_x` and check local neighborhood
                const pivot = lowerBoundX(s, n, data_x);
                const start = pivot -| 2;
                const end = @min(pivot + 3, n);
                for (start..end) |i| {
                    const px = s.xAt(i);
                    const py = s.yAt(i);
                    if (!std.math.isFinite(px) or !std.math.isFinite(py)) continue;
                    const dx = (px - data_x) * inv_x_span;
                    const dy = (py - data_y) * inv_y_span;
                    const d2 = dx * dx + dy * dy;
                    if (d2 < best_dist_sq) {
                        best_dist_sq = d2;
                        best_series = layer_idx;
                        best_index = i;
                        best_y = py;
                    }
                }
            } else {
                for (0..n) |i| {
                    const px = s.xAt(i);
                    const py = s.yAt(i);
                    if (!std.math.isFinite(px) or !std.math.isFinite(py)) continue;
                    const dx = (px - data_x) * inv_x_span;
                    const dy = (py - data_y) * inv_y_span;
                    const d2 = dx * dx + dy * dy;
                    if (d2 < best_dist_sq) {
                        best_dist_sq = d2;
                        best_series = layer_idx;
                        best_index = i;
                        best_y = py;
                    }
                }
            }
        }

        return .{
            .cell_x = local_x,
            .cell_y = local_y,
            .data_x = data_x,
            .data_y = data_y,
            .nearest_series = best_series,
            .nearest_index = best_index,
            .nearest_y = best_y,
        };
    }

    /// Pure zoom helper: scales `domain` around `around_x` by `factor` (`< 1` zooms in,
    /// `> 1` zooms out), clamped strictly within `limit` without collapsing to zero span.
    pub fn zoomX(domain: [2]f64, around_x: f64, factor: f64, limit: [2]f64) [2]f64 {
        if (!isValidDomain(domain) or !isValidDomain(limit)) return domain;
        if (!std.math.isFinite(around_x) or !std.math.isFinite(factor) or factor <= 0.0) return domain;

        const lim_span = limit[1] - limit[0];
        const min_span = @max(lim_span * 1e-6, 1e-9);
        const anchor = std.math.clamp(around_x, domain[0], domain[1]);

        var lo = anchor - (anchor - domain[0]) * factor;
        var hi = anchor + (domain[1] - anchor) * factor;

        if (hi - lo < min_span) {
            const half = min_span * 0.5;
            lo = anchor - half;
            hi = anchor + half;
        }

        if (lo < limit[0]) lo = limit[0];
        if (hi > limit[1]) hi = limit[1];
        if (hi - lo < min_span) {
            if (lo + min_span <= limit[1]) {
                hi = lo + min_span;
            } else {
                lo = @max(limit[0], hi - min_span);
            }
        }

        return .{ lo, hi };
    }

    /// Pure pan helper: shifts `domain` by `dx_cells` terminal columns across a
    /// `plot_w`-column plot area, preserving domain width and clamping to `limit`.
    pub fn panX(domain: [2]f64, dx_cells: i32, plot_w: u16, limit: [2]f64) [2]f64 {
        if (dx_cells == 0 or plot_w == 0) return domain;
        if (!isValidDomain(domain) or !isValidDomain(limit)) return domain;

        const span = domain[1] - domain[0];
        const lim_span = limit[1] - limit[0];
        if (span >= lim_span) return limit;

        const delta = (@as(f64, @floatFromInt(dx_cells)) / @as(f64, @floatFromInt(plot_w))) * span;
        var lo = domain[0] + delta;
        var hi = domain[1] + delta;

        if (lo < limit[0]) {
            lo = limit[0];
            hi = limit[0] + span;
        }
        if (hi > limit[1]) {
            hi = limit[1];
            lo = limit[1] - span;
        }

        return .{ lo, hi };
    }

    /// Compute the full data extent of X across all visible layers (useful as `limit` for zoom/pan).
    pub fn dataExtentX(self: *const Plot) [2]f64 {
        return computeAutoDomain(self.layers, .x);
    }

    /// Compute the full data extent of Y across all visible layers.
    pub fn dataExtentY(self: *const Plot) [2]f64 {
        return computeAutoDomain(self.layers, .y);
    }

    pub fn localWidget(self: *const Plot) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = null,
            .getPreferredHeightFn = null,
            .viewFn = render,
        };
    }

    pub fn node(self: *const Plot) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    pub fn nodeSized(self: *const Plot, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Internal Label Scratch Allocation
    // ─────────────────────────────────────────────────────────────────────────

    fn resetLabels(self: *Plot) void {
        self.label_len = 0;
    }

    fn allocLabelFmt(self: *Plot, comptime fmt: []const u8, args: anytype) []const u8 {
        const rem = self.label_buf[self.label_len..];
        const written = std.fmt.bufPrint(rem, fmt, args) catch return "";
        self.label_len += written.len;
        return written;
    }

    fn formatTickValue(self: *Plot, value: f64, step: f64) []const u8 {
        if (!std.math.isFinite(value)) return "?";
        const v = if (@abs(value) < @max(step * 1e-9, 1e-12)) 0.0 else value;
        const abs_v = @abs(v);

        var tmp: [64]u8 = undefined;
        const raw: []const u8 = if (abs_v >= 1e9)
            formatScaled(&tmp, v / 1e9, "G")
        else if (abs_v >= 1e6)
            formatScaled(&tmp, v / 1e6, "M")
        else if (abs_v >= 1e4)
            formatScaled(&tmp, v / 1e3, "k")
        else if (step >= 1.0 and @abs(v - @round(v)) < 1e-6)
            std.fmt.bufPrint(&tmp, "{d:.0}", .{v}) catch "?"
        else if (step >= 0.1)
            trimTrailingZeros(std.fmt.bufPrint(&tmp, "{d:.1}", .{v}) catch "?")
        else if (step >= 0.01)
            trimTrailingZeros(std.fmt.bufPrint(&tmp, "{d:.2}", .{v}) catch "?")
        else
            trimTrailingZeros(std.fmt.bufPrint(&tmp, "{d:.3}", .{v}) catch "?");

        const rem = self.label_buf[self.label_len..];
        if (raw.len > rem.len) return "";
        @memcpy(rem[0..raw.len], raw);
        const out = rem[0..raw.len];
        self.label_len += raw.len;
        return out;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Main Render Pipeline
    // ─────────────────────────────────────────────────────────────────────────

    fn render(ptr: *anyopaque, size: Size, allocator: Allocator) ![]DrawCommand {
        const self: *Plot = @ptrCast(@alignCast(ptr));
        var commands: std.ArrayList(DrawCommand) = .empty;
        errdefer commands.deinit(allocator);

        self.resetLabels();

        if (size.w == 0 or size.h == 0) {
            self.last_layout = .{
                .plot_rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
                .x_domain = self.resolveDomain(.x),
                .y_domain = self.resolveDomain(.y),
            };
            return commands.toOwnedSlice(allocator);
        }

        const x_dom = self.resolveDomain(.x);
        const y_dom = self.resolveDomain(.y);

        // Degenerate tiny sizes (1x1..3x3): skip gutters and render pixel marks directly.
        if (size.w < 4 or size.h < 4) {
            const pr = Rect{ .x = 0, .y = 0, .w = size.w, .h = size.h };
            self.last_layout = .{ .plot_rect = pr, .x_domain = x_dom, .y_domain = y_dom };
            try self.rasterizeLayers(pr, x_dom, y_dom, allocator);
            const surf_cmds = try encodeToCommands(&self.surface, self.encoder, pr.w, pr.h, allocator);
            defer allocator.free(surf_cmds);
            try commands.appendSlice(allocator, surf_cmds);
            return commands.toOwnedSlice(allocator);
        }

        // 1. Reserve cell gutters (title/legend top, X axis/ticks bottom, Y ticks/axis left).
        const has_legend = self.show_legend and self.hasNamedVisibleSeries();
        const top_h: u16 = if ((self.title != null or has_legend) and size.h >= 5) 1 else 0;
        const bot_h: u16 = if (size.h >= top_h + 4) 2 else if (size.h >= top_h + 3) 1 else 0;
        const plot_h: u16 = size.h - top_h - bot_h;

        // Pre-compute Y ticks to measure left gutter width cleanly.
        const max_y_ticks: usize = @max(@as(usize, 2), @min(MAX_TICKS, @as(usize, plot_h) / 2 + 1));
        const y_ticks = self.computeTicks(y_dom, max_y_ticks);

        var max_y_label_cols: u16 = 0;
        for (y_ticks.slice()) |t| {
            max_y_label_cols = @max(max_y_label_cols, layout.utf8ColumnCount(t.label));
        }

        // Left gutter = label + 1 space + 1 axis border col (`│`), clamped so plot_w >= 2.
        const desired_left: u16 = if (max_y_label_cols > 0) max_y_label_cols +| 2 else 1;
        const max_left: u16 = size.w -| 2;
        const left_w: u16 = @min(desired_left, max_left);
        const plot_w: u16 = size.w - left_w;

        const plot_rect = Rect{
            .x = left_w,
            .y = top_h,
            .w = plot_w,
            .h = plot_h,
        };

        self.last_layout = .{
            .plot_rect = plot_rect,
            .x_domain = x_dom,
            .y_domain = y_dom,
        };

        const max_x_ticks: usize = @max(@as(usize, 2), @min(MAX_TICKS, @as(usize, plot_w) / 8 + 1));
        const x_ticks = self.computeTicks(x_dom, max_x_ticks);

        // 2. Rasterize all pixel data layers into `self.surface` and encode to DrawCommands.
        try self.rasterizeLayers(plot_rect, x_dom, y_dom, allocator);
        const surf_cmds = try encodeToCommands(&self.surface, self.encoder, plot_rect.w, plot_rect.h, allocator);
        defer allocator.free(surf_cmds);
        layout.translateCommands(surf_cmds, plot_rect.x, plot_rect.y);
        try commands.appendSlice(allocator, surf_cmds);

        // 3. Draw dim grid lines in cells ONLY on empty surface cells so data marks always win.
        if (self.show_grid and plot_rect.w > 0 and plot_rect.h > 0) {
            try self.emitGrid(plot_rect, x_dom, y_dom, x_ticks.slice(), y_ticks.slice(), &commands, allocator);
        }

        // 4. Draw title & legend in top gutter (cells).
        if (top_h > 0) {
            try self.emitTopBar(size.w, has_legend, &commands, allocator);
        }

        // 5. Draw Y axis border & tick labels (cells).
        if (left_w > 0) {
            try self.emitYAxis(plot_rect, y_dom, y_ticks.slice(), &commands, allocator);
        }

        // 6. Draw X axis border & tick labels (cells).
        if (bot_h > 0) {
            try self.emitXAxis(size.w, plot_rect, bot_h, x_dom, x_ticks.slice(), &commands, allocator);
        }

        // 7. Draw rule_y / rule_x text labels in cells.
        try self.emitRuleLabels(plot_rect, x_dom, y_dom, &commands, allocator);

        // 8. Draw interactive crosshair + highlight dot + compact readout (cells).
        if (self.hover) |hv| {
            try self.emitCrosshair(plot_rect, y_dom, hv, &commands, allocator);
        }

        try commands.append(allocator, .reset_attributes);
        return commands.toOwnedSlice(allocator);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Domain & Heckbert Nice Ticks
    // ─────────────────────────────────────────────────────────────────────────

    fn resolveDomain(self: *const Plot, comptime axis: Axis) [2]f64 {
        const explicit = if (axis == .x) self.x_domain else self.y_domain;
        if (explicit) |dom| {
            if (std.math.isFinite(dom[0]) and std.math.isFinite(dom[1])) {
                var lo = @min(dom[0], dom[1]);
                var hi = @max(dom[0], dom[1]);
                if (hi - lo <= 1e-12) {
                    const pad = @max(@abs(lo) * 0.1, 1.0);
                    lo -= pad;
                    hi += pad;
                }
                return .{ lo, hi };
            }
        }
        return computeAutoDomain(self.layers, axis);
    }

    fn computeTicks(self: *Plot, domain: [2]f64, max_ticks: usize) TickList {
        var list = TickList{};
        const span = domain[1] - domain[0];
        if (!std.math.isFinite(span) or span <= 0.0) return list;

        const target: usize = std.math.clamp(max_ticks, 2, MAX_TICKS);
        const nice_range = niceNum(span, false);
        const step = niceNum(nice_range / @as(f64, @floatFromInt(target - 1)), true);
        if (!std.math.isFinite(step) or step <= 0.0) return list;

        const start = @ceil(domain[0] / step - 1e-9) * step;
        const end = @floor(domain[1] / step + 1e-9) * step;

        var v = start;
        var iter: usize = 0;
        while (v <= end + step * 1e-6 and list.len < MAX_TICKS and iter < MAX_TICKS * 2) : (iter += 1) {
            if (v >= domain[0] - step * 1e-6 and v <= domain[1] + step * 1e-6) {
                const clamped_v = std.math.clamp(v, domain[0], domain[1]);
                const lbl = self.formatTickValue(clamped_v, step);
                if (lbl.len > 0) {
                    list.items[list.len] = .{ .value = clamped_v, .label = lbl };
                    list.len += 1;
                }
            }
            v += step;
        }

        // Fallback: if no interior nice ticks fell inside domain, emit endpoints.
        if (list.len == 0) {
            const lbl0 = self.formatTickValue(domain[0], span);
            if (lbl0.len > 0) {
                list.items[list.len] = .{ .value = domain[0], .label = lbl0 };
                list.len += 1;
            }
            const lbl1 = self.formatTickValue(domain[1], span);
            if (lbl1.len > 0 and list.len < MAX_TICKS) {
                list.items[list.len] = .{ .value = domain[1], .label = lbl1 };
                list.len += 1;
            }
        }

        return list;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Pixel-Layer Rasterization (with M4 Min/Max Decimation)
    // ─────────────────────────────────────────────────────────────────────────

    fn rasterizeLayers(
        self: *Plot,
        plot_rect: Rect,
        x_dom: [2]f64,
        y_dom: [2]f64,
        allocator: Allocator,
    ) !void {
        const ppc = self.encoder.pixelsPerCell();
        const px_w_u32 = @as(u32, plot_rect.w) * @as(u32, ppc.x);
        const px_h_u32 = @as(u32, plot_rect.h) * @as(u32, ppc.y);
        const px_w: u16 = @intCast(@min(px_w_u32, std.math.maxInt(u16)));
        const px_h: u16 = @intCast(@min(px_h_u32, std.math.maxInt(u16)));

        try self.surface.resize(px_w, px_h);
        if (px_w == 0 or px_h == 0) return;
        self.surface.clear(Rgba.transparent);

        for (self.layers) |layer| {
            switch (layer) {
                .area => |a| {
                    if (!a.series.visible) continue;
                    try self.rasterizeArea(a.series, a.fill_alpha, x_dom, y_dom, allocator);
                },
                .line => |l| {
                    if (!l.series.visible) continue;
                    try self.rasterizeLine(l.series, l.step, x_dom, y_dom, allocator);
                },
                .scatter => |s| {
                    if (!s.series.visible) continue;
                    self.rasterizeScatter(s.series, x_dom, y_dom);
                },
                .rule_y => |r| {
                    self.rasterizeRuleY(r.value, r.color, y_dom);
                },
                .rule_x => |r| {
                    self.rasterizeRuleX(r.value, r.color, x_dom);
                },
            }
        }
    }

    fn rasterizeLine(
        self: *Plot,
        s: PlotSeries,
        step_mode: bool,
        x_dom: [2]f64,
        y_dom: [2]f64,
        allocator: Allocator,
    ) !void {
        const n = s.len();
        if (n == 0) return;
        const stroke = rgbToRgba(s.color);
        const px_w = self.surface.width;
        const px_h = self.surface.height;

        if (n == 1) {
            const x0 = s.xAt(0);
            const y0 = s.yAt(0);
            if (std.math.isFinite(x0) and std.math.isFinite(y0)) {
                const ix = dataToPxI32(x0, x_dom, px_w, false);
                const iy = dataToPxI32(y0, y_dom, px_h, true);
                self.surface.setPixel(ix, iy, stroke);
            }
            return;
        }

        // Use M4 per-pixel-column min/max decimation for large monotonic series.
        if (n > @as(usize, px_w) * 2 and isMonotonicX(s, n)) {
            try self.rasterizeLineM4(s, n, step_mode, x_dom, y_dom, stroke, allocator);
            return;
        }

        var prev_valid = false;
        var prev_x: i32 = 0;
        var prev_y: i32 = 0;

        for (0..n) |i| {
            const xv = s.xAt(i);
            const yv = s.yAt(i);
            if (!std.math.isFinite(xv) or !std.math.isFinite(yv)) {
                prev_valid = false;
                continue;
            }
            const cur_x = dataToPxI32(xv, x_dom, px_w, false);
            const cur_y = dataToPxI32(yv, y_dom, px_h, true);
            if (prev_valid) {
                if (step_mode) {
                    self.surface.drawLine(prev_x, prev_y, cur_x, prev_y, stroke);
                    self.surface.drawLine(cur_x, prev_y, cur_x, cur_y, stroke);
                } else {
                    self.surface.drawLine(prev_x, prev_y, cur_x, cur_y, stroke);
                }
            }
            prev_x = cur_x;
            prev_y = cur_y;
            prev_valid = true;
        }
    }

    fn rasterizeLineM4(
        self: *Plot,
        s: PlotSeries,
        n: usize,
        step_mode: bool,
        x_dom: [2]f64,
        y_dom: [2]f64,
        stroke: Rgba,
        allocator: Allocator,
    ) !void {
        const px_w: usize = self.surface.width;
        const px_h: u16 = self.surface.height;
        if (px_w == 0 or px_h == 0) return;

        const buckets = try allocator.alloc(ColumnBucket, px_w);
        defer allocator.free(buckets);
        @memset(buckets, .{});

        const lo_idx = lowerBoundX(s, n, x_dom[0]) -| 1;
        const hi_idx = @min(upperBoundX(s, n, x_dom[1]) + 1, n);

        var saw_gap = false;
        var left_anchor: ?struct { x: i32, y: i32 } = null;
        var right_anchor: ?struct { x: i32, y: i32 } = null;

        for (lo_idx..hi_idx) |i| {
            const xv = s.xAt(i);
            const yv = s.yAt(i);
            if (!std.math.isFinite(xv) or !std.math.isFinite(yv)) {
                saw_gap = true;
                continue;
            }
            const px = dataToPxI32(xv, x_dom, @intCast(px_w), false);
            const py = dataToPxI32(yv, y_dom, px_h, true);

            if (px < 0) {
                left_anchor = .{ .x = px, .y = py };
                saw_gap = false;
                continue;
            }
            if (px >= @as(i32, @intCast(px_w))) {
                if (right_anchor == null and !saw_gap) {
                    right_anchor = .{ .x = px, .y = py };
                }
                break;
            }

            const col: usize = @intCast(px);
            var b = &buckets[col];
            if (b.count == 0) {
                b.first_y = py;
                b.min_y = py;
                b.max_y = py;
                b.last_y = py;
                b.gap_before = saw_gap;
            } else {
                if (py < b.min_y) b.min_y = py;
                if (py > b.max_y) b.max_y = py;
                b.last_y = py;
            }
            b.count += 1;
            saw_gap = false;
        }

        var has_prev = false;
        var prev_x: i32 = 0;
        var prev_y: i32 = 0;

        if (left_anchor) |la| {
            has_prev = true;
            prev_x = la.x;
            prev_y = la.y;
        }

        for (0..px_w) |col| {
            const b = buckets[col];
            if (b.count == 0) continue;
            const cx: i32 = @intCast(col);

            if (has_prev and !b.gap_before) {
                if (step_mode) {
                    self.surface.drawLine(prev_x, prev_y, cx, prev_y, stroke);
                    self.surface.drawLine(cx, prev_y, cx, b.first_y, stroke);
                } else {
                    self.surface.drawLine(prev_x, prev_y, cx, b.first_y, stroke);
                }
            }
            // Preserve exact column extrema (min_y..max_y)
            self.surface.drawLine(cx, b.min_y, cx, b.max_y, stroke);

            has_prev = true;
            prev_x = cx;
            prev_y = b.last_y;
        }

        if (has_prev) {
            if (right_anchor) |ra| {
                if (step_mode) {
                    self.surface.drawLine(prev_x, prev_y, ra.x, prev_y, stroke);
                    self.surface.drawLine(ra.x, prev_y, ra.x, ra.y, stroke);
                } else {
                    self.surface.drawLine(prev_x, prev_y, ra.x, ra.y, stroke);
                }
            }
        }
    }

    fn rasterizeArea(
        self: *Plot,
        s: PlotSeries,
        fill_alpha: f32,
        x_dom: [2]f64,
        y_dom: [2]f64,
        allocator: Allocator,
    ) !void {
        const n = s.len();
        if (n == 0) return;

        const px_w: usize = self.surface.width;
        const px_h: u16 = self.surface.height;
        if (px_w == 0 or px_h == 0) return;

        const alpha = if (std.math.isFinite(fill_alpha)) std.math.clamp(fill_alpha, 0.0, 1.0) else 0.35;
        const base_val = std.math.clamp(0.0, y_dom[0], y_dom[1]);
        const base_y = dataToPxI32(base_val, y_dom, px_h, true);
        const fill_rgba = makeAreaFillColor(s.color, alpha);
        const is_braille = self.encoder == .braille;

        // Per-column envelope for clean fill without overdraw artifacts.
        const col_has = try allocator.alloc(bool, px_w);
        defer allocator.free(col_has);
        @memset(col_has, false);

        const col_y = try allocator.alloc(i32, px_w);
        defer allocator.free(col_y);
        @memset(col_y, base_y);

        if (n > px_w * 2 and isMonotonicX(s, n)) {
            const lo_idx = lowerBoundX(s, n, x_dom[0]) -| 1;
            const hi_idx = @min(upperBoundX(s, n, x_dom[1]) + 1, n);
            var prev_valid = false;
            var prev_x: i32 = 0;
            var prev_y: i32 = 0;

            for (lo_idx..hi_idx) |i| {
                const xv = s.xAt(i);
                const yv = s.yAt(i);
                if (!std.math.isFinite(xv) or !std.math.isFinite(yv)) {
                    prev_valid = false;
                    continue;
                }
                const cx = dataToPxI32(xv, x_dom, @intCast(px_w), false);
                const cy = dataToPxI32(yv, y_dom, px_h, true);
                if (cx >= 0 and cx < @as(i32, @intCast(px_w))) {
                    const ucol: usize = @intCast(cx);
                    if (!col_has[ucol] or @abs(cy - base_y) > @abs(col_y[ucol] - base_y)) {
                        col_has[ucol] = true;
                        col_y[ucol] = cy;
                    }
                }
                if (prev_valid and @abs(cx - prev_x) > 1) {
                    interpolateAreaColumns(prev_x, prev_y, cx, cy, base_y, col_has, col_y);
                }
                prev_x = cx;
                prev_y = cy;
                prev_valid = true;
            }
        } else {
            var prev_valid = false;
            var prev_x: i32 = 0;
            var prev_y: i32 = 0;

            for (0..n) |i| {
                const xv = s.xAt(i);
                const yv = s.yAt(i);
                if (!std.math.isFinite(xv) or !std.math.isFinite(yv)) {
                    prev_valid = false;
                    continue;
                }
                const cx = dataToPxI32(xv, x_dom, @intCast(px_w), false);
                const cy = dataToPxI32(yv, y_dom, px_h, true);
                if (prev_valid) {
                    interpolateAreaColumns(prev_x, prev_y, cx, cy, base_y, col_has, col_y);
                } else if (cx >= 0 and cx < @as(i32, @intCast(px_w))) {
                    const ucol: usize = @intCast(cx);
                    col_has[ucol] = true;
                    col_y[ucol] = cy;
                }
                prev_x = cx;
                prev_y = cy;
                prev_valid = true;
            }
        }

        // Fill vertical spans from curve to baseline.
        const max_y_i32: i32 = @as(i32, px_h) - 1;
        for (0..px_w) |col| {
            if (!col_has[col]) continue;
            const top_y = std.math.clamp(@min(col_y[col], base_y), 0, max_y_i32);
            const bot_y = std.math.clamp(@max(col_y[col], base_y), 0, max_y_i32);
            const cx: i32 = @intCast(col);
            var py = top_y;
            while (py <= bot_y) : (py += 1) {
                if (is_braille) {
                    // Subtle checkerboard stipple in braille so fill stays airy under top stroke.
                    if (((cx + py) & 1) == 0) {
                        self.surface.setPixel(cx, py, fill_rgba);
                    }
                } else {
                    self.surface.setPixel(cx, py, fill_rgba);
                }
            }
        }

        // Crisp opaque top stroke over the filled region.
        try self.rasterizeLine(s, false, x_dom, y_dom, allocator);
    }

    fn rasterizeScatter(self: *Plot, s: PlotSeries, x_dom: [2]f64, y_dom: [2]f64) void {
        const n = s.len();
        if (n == 0) return;
        const color = rgbToRgba(s.color);
        const px_w = self.surface.width;
        const px_h = self.surface.height;
        const dot_size: i32 = if (px_w >= 4 and px_h >= 4) 2 else 1;

        for (0..n) |i| {
            const xv = s.xAt(i);
            const yv = s.yAt(i);
            if (!std.math.isFinite(xv) or !std.math.isFinite(yv)) continue;
            if (xv < x_dom[0] or xv > x_dom[1] or yv < y_dom[0] or yv > y_dom[1]) continue;
            const px = dataToPxI32(xv, x_dom, px_w, false);
            const py = dataToPxI32(yv, y_dom, px_h, true);
            self.surface.fillRect(px, py, dot_size, dot_size, color);
        }
    }

    fn rasterizeRuleY(self: *Plot, value: f64, color: Rgb, y_dom: [2]f64) void {
        if (!std.math.isFinite(value)) return;
        if (value < y_dom[0] or value > y_dom[1]) return;
        const py = dataToPxI32(value, y_dom, self.surface.height, true);
        const rgba = rgbToRgba(color);
        var x: i32 = 0;
        while (x < @as(i32, self.surface.width)) : (x += 1) {
            // Crisp dashed pattern: 2px on, 2px off
            if ((x & 2) == 0) {
                self.surface.setPixel(x, py, rgba);
            }
        }
    }

    fn rasterizeRuleX(self: *Plot, value: f64, color: Rgb, x_dom: [2]f64) void {
        if (!std.math.isFinite(value)) return;
        if (value < x_dom[0] or value > x_dom[1]) return;
        const px = dataToPxI32(value, x_dom, self.surface.width, false);
        const rgba = rgbToRgba(color);
        var y: i32 = 0;
        while (y < @as(i32, self.surface.height)) : (y += 1) {
            if ((y & 2) == 0) {
                self.surface.setPixel(px, y, rgba);
            }
        }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Cell-Layer Rendering (Grid, Title, Legend, Axes, Rule Labels, Crosshair)
    // ─────────────────────────────────────────────────────────────────────────

    fn isSurfaceCellEmpty(self: *const Plot, cx: u16, cy: u16) bool {
        const ppc = self.encoder.pixelsPerCell();
        const x0: usize = @as(usize, cx) * @as(usize, ppc.x);
        const y0: usize = @as(usize, cy) * @as(usize, ppc.y);
        const x1: usize = @min(x0 + @as(usize, ppc.x), self.surface.width);
        const y1: usize = @min(y0 + @as(usize, ppc.y), self.surface.height);
        for (y0..y1) |py| {
            for (x0..x1) |px| {
                if (self.surface.getPixel(@intCast(px), @intCast(py)).a > 0) {
                    return false;
                }
            }
        }
        return true;
    }

    fn emitGrid(
        self: *const Plot,
        pr: Rect,
        x_dom: [2]f64,
        y_dom: [2]f64,
        x_ticks: []const Tick,
        y_ticks: []const Tick,
        commands: *std.ArrayList(DrawCommand),
        allocator: Allocator,
    ) !void {
        // Track which rows/cols have grid lines (capped to reasonable stack bitsets).
        var y_rows: [MAX_TICKS]u16 = undefined;
        var y_row_len: usize = 0;
        for (y_ticks) |t| {
            const cy = dataToCellY(t.value, y_dom, pr.h);
            var dup = false;
            for (y_rows[0..y_row_len]) |r| {
                if (r == cy) {
                    dup = true;
                    break;
                }
            }
            if (!dup and y_row_len < MAX_TICKS) {
                y_rows[y_row_len] = cy;
                y_row_len += 1;
            }
        }

        var x_cols: [MAX_TICKS]u16 = undefined;
        var x_col_len: usize = 0;
        for (x_ticks) |t| {
            const cx = dataToCellX(t.value, x_dom, pr.w);
            var dup = false;
            for (x_cols[0..x_col_len]) |c| {
                if (c == cx) {
                    dup = true;
                    break;
                }
            }
            if (!dup and x_col_len < MAX_TICKS) {
                x_cols[x_col_len] = cx;
                x_col_len += 1;
            }
        }

        if (y_row_len == 0 and x_col_len == 0) return;
        try commands.append(allocator, .{ .set_style = self.grid_style });

        // Horizontal Y grid lines on empty cells
        for (y_rows[0..y_row_len]) |cy| {
            var cx: u16 = 0;
            while (cx < pr.w) : (cx += 1) {
                if (!self.isSurfaceCellEmpty(cx, cy)) continue;
                var is_x_grid = false;
                for (x_cols[0..x_col_len]) |xc| {
                    if (xc == cx) {
                        is_x_grid = true;
                        break;
                    }
                }
                try commands.append(allocator, .{ .move_cursor = .{ .x = pr.x + cx, .y = pr.y + cy } });
                try commands.append(allocator, .{ .draw_text = .{ .text = if (is_x_grid) "┼" else "┄" } });
            }
        }

        // Vertical X grid lines on empty cells (skip intersections already drawn)
        for (x_cols[0..x_col_len]) |cx| {
            var cy: u16 = 0;
            while (cy < pr.h) : (cy += 1) {
                var on_y = false;
                for (y_rows[0..y_row_len]) |yr| {
                    if (yr == cy) {
                        on_y = true;
                        break;
                    }
                }
                if (on_y) continue;
                if (!self.isSurfaceCellEmpty(cx, cy)) continue;
                try commands.append(allocator, .{ .move_cursor = .{ .x = pr.x + cx, .y = pr.y + cy } });
                try commands.append(allocator, .{ .draw_text = .{ .text = "┆" } });
            }
        }

        try commands.append(allocator, .reset_attributes);
    }

    fn emitTopBar(
        self: *const Plot,
        total_w: u16,
        has_legend: bool,
        commands: *std.ArrayList(DrawCommand),
        allocator: Allocator,
    ) !void {
        var title_end_x: u16 = 0;
        if (self.title) |t| {
            if (t.len > 0) {
                const max_title_cols = if (has_legend and total_w > 12) total_w / 2 else total_w;
                const fit_bytes = layout.utf8BytesForColumns(t, max_title_cols);
                if (fit_bytes > 0) {
                    const shown = t[0..fit_bytes];
                    try commands.append(allocator, .{ .move_cursor = .{ .x = 0, .y = 0 } });
                    if (!self.title_style.isEmpty()) {
                        try commands.append(allocator, .{ .set_style = self.title_style });
                    }
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                    if (!self.title_style.isEmpty()) {
                        try commands.append(allocator, .reset_attributes);
                    }
                    title_end_x = layout.utf8ColumnCount(shown) +| 1;
                }
            }
        }

        if (!has_legend or title_end_x >= total_w) return;

        // Measure legend width (right-aligned): "■ name  ■ name"
        const avail_w: u16 = total_w - title_end_x;
        var legend_w: u16 = 0;
        var count: usize = 0;
        for (self.layers) |layer| {
            const s = layer.seriesOf() orelse continue;
            if (!s.visible or s.name.len == 0) continue;
            const entry_w: u16 = 2 +| layout.utf8ColumnCount(s.name); // "■ " + name
            const sep_w: u16 = if (count > 0) 2 else 0;
            if (legend_w +| sep_w +| entry_w > avail_w) break;
            legend_w +|= sep_w +| entry_w;
            count += 1;
        }

        if (count == 0 or legend_w == 0) return;

        var cur_x: u16 = total_w - legend_w;
        var drawn: usize = 0;
        for (self.layers) |layer| {
            if (drawn >= count) break;
            const s = layer.seriesOf() orelse continue;
            if (!s.visible or s.name.len == 0) continue;

            if (drawn > 0) {
                cur_x +|= 2;
            }
            try commands.append(allocator, .{ .move_cursor = .{ .x = cur_x, .y = 0 } });
            try commands.append(allocator, .{ .set_style = .{ .fg = s.color.toStyleColor() } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "■" } });
            cur_x +|= 2;

            if (cur_x < total_w) {
                const name_fit = layout.utf8BytesForColumns(s.name, total_w - cur_x);
                if (name_fit > 0) {
                    const shown = s.name[0..name_fit];
                    try commands.append(allocator, .{ .move_cursor = .{ .x = cur_x, .y = 0 } });
                    if (!self.legend_style.isEmpty()) {
                        try commands.append(allocator, .{ .set_style = self.legend_style });
                    } else {
                        try commands.append(allocator, .reset_attributes);
                    }
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                    cur_x +|= layout.utf8ColumnCount(shown);
                }
            }
            drawn += 1;
        }
        try commands.append(allocator, .reset_attributes);
    }

    fn emitYAxis(
        self: *const Plot,
        pr: Rect,
        y_dom: [2]f64,
        y_ticks: []const Tick,
        commands: *std.ArrayList(DrawCommand),
        allocator: Allocator,
    ) !void {
        const axis_x: u16 = pr.x - 1;
        const label_area_w: u16 = if (pr.x >= 2) pr.x - 2 else 0;

        // Draw vertical axis spine
        try commands.append(allocator, .{ .set_style = self.axis_style });
        var cy: u16 = 0;
        while (cy < pr.h) : (cy += 1) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = axis_x, .y = pr.y + cy } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });
        }

        // Draw tick marks (`┤`) and right-aligned labels without row collisions
        var used_rows: [MAX_TICKS]u16 = undefined;
        var used_len: usize = 0;

        for (y_ticks) |t| {
            const row = dataToCellY(t.value, y_dom, pr.h);
            var dup = false;
            for (used_rows[0..used_len]) |r| {
                if (r == row) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;
            if (used_len < MAX_TICKS) {
                used_rows[used_len] = row;
                used_len += 1;
            }

            try commands.append(allocator, .{ .set_style = self.axis_style });
            try commands.append(allocator, .{ .move_cursor = .{ .x = axis_x, .y = pr.y + row } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "┤" } });

            if (label_area_w > 0 and t.label.len > 0) {
                const fit = layout.utf8BytesForColumns(t.label, label_area_w);
                if (fit > 0) {
                    const shown = t.label[0..fit];
                    const cols = layout.utf8ColumnCount(shown);
                    const start_x: u16 = label_area_w -| cols;
                    try commands.append(allocator, .{ .set_style = self.label_style });
                    try commands.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = pr.y + row } });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                }
            }
        }

        try commands.append(allocator, .reset_attributes);
    }

    fn emitXAxis(
        self: *const Plot,
        total_w: u16,
        pr: Rect,
        bot_h: u16,
        x_dom: [2]f64,
        x_ticks: []const Tick,
        commands: *std.ArrayList(DrawCommand),
        allocator: Allocator,
    ) !void {
        const axis_y: u16 = pr.bottom();

        try commands.append(allocator, .{ .set_style = self.axis_style });

        // Corner `└`
        if (pr.x > 0) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = pr.x - 1, .y = axis_y } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "└" } });
        }

        // Horizontal axis spine
        var cx: u16 = 0;
        while (cx < pr.w) : (cx += 1) {
            try commands.append(allocator, .{ .move_cursor = .{ .x = pr.x + cx, .y = axis_y } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "─" } });
        }

        // X tick marks (`┬`) and non-overlapping centered labels
        var last_label_end: u16 = 0;
        for (x_ticks) |t| {
            const local_cx = dataToCellX(t.value, x_dom, pr.w);
            const screen_x = pr.x + local_cx;

            try commands.append(allocator, .{ .set_style = self.axis_style });
            try commands.append(allocator, .{ .move_cursor = .{ .x = screen_x, .y = axis_y } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "┬" } });

            if (bot_h >= 2 and t.label.len > 0) {
                const label_y = axis_y + 1;
                const cols = layout.utf8ColumnCount(t.label);
                if (cols == 0 or cols > total_w) continue;
                const half = cols / 2;
                var start_x: u16 = if (screen_x >= half) screen_x - half else 0;
                if (start_x +| cols > total_w) {
                    start_x = total_w - cols;
                }
                if (last_label_end > 0 and start_x < last_label_end +| 1) {
                    continue;
                }
                const fit = layout.utf8BytesForColumns(t.label, total_w - start_x);
                if (fit > 0) {
                    const shown = t.label[0..fit];
                    try commands.append(allocator, .{ .set_style = self.label_style });
                    try commands.append(allocator, .{ .move_cursor = .{ .x = start_x, .y = label_y } });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                    last_label_end = start_x +| layout.utf8ColumnCount(shown);
                }
            }
        }

        try commands.append(allocator, .reset_attributes);
    }

    fn emitRuleLabels(
        self: *const Plot,
        pr: Rect,
        x_dom: [2]f64,
        y_dom: [2]f64,
        commands: *std.ArrayList(DrawCommand),
        allocator: Allocator,
    ) !void {
        if (pr.w == 0 or pr.h == 0) return;

        for (self.layers) |layer| {
            switch (layer) {
                .rule_y => |r| {
                    const lbl = r.label orelse continue;
                    if (lbl.len == 0 or !std.math.isFinite(r.value)) continue;
                    if (r.value < y_dom[0] or r.value > y_dom[1]) continue;
                    const cy = dataToCellY(r.value, y_dom, pr.h);
                    const fit = layout.utf8BytesForColumns(lbl, pr.w);
                    if (fit == 0) continue;
                    const shown = lbl[0..fit];
                    const cols = layout.utf8ColumnCount(shown);
                    const rx = pr.x + (pr.w -| cols);
                    try commands.append(allocator, .{ .set_style = .{ .fg = r.color.toStyleColor(), .bold = true } });
                    try commands.append(allocator, .{ .move_cursor = .{ .x = rx, .y = pr.y + cy } });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                    try commands.append(allocator, .reset_attributes);
                },
                .rule_x => |r| {
                    const lbl = r.label orelse continue;
                    if (lbl.len == 0 or !std.math.isFinite(r.value)) continue;
                    if (r.value < x_dom[0] or r.value > x_dom[1]) continue;
                    const cx = dataToCellX(r.value, x_dom, pr.w);
                    const avail = pr.w -| cx;
                    const fit = layout.utf8BytesForColumns(lbl, avail);
                    if (fit == 0) continue;
                    const shown = lbl[0..fit];
                    try commands.append(allocator, .{ .set_style = .{ .fg = r.color.toStyleColor(), .bold = true } });
                    try commands.append(allocator, .{ .move_cursor = .{ .x = pr.x + cx, .y = pr.y } });
                    try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
                    try commands.append(allocator, .reset_attributes);
                },
                else => {},
            }
        }
    }

    fn emitCrosshair(
        self: *Plot,
        pr: Rect,
        y_dom: [2]f64,
        hv: Hover,
        commands: *std.ArrayList(DrawCommand),
        allocator: Allocator,
    ) !void {
        if (pr.w == 0 or pr.h == 0) return;
        if (hv.cell_x < pr.x or hv.cell_x >= pr.right()) return;
        if (hv.cell_y < pr.y or hv.cell_y >= pr.bottom()) return;

        var highlight_row: ?u16 = null;
        var highlight_color: Rgb = Rgb.fromHex(0xFFFFFF);
        var series_name: ?[]const u8 = null;

        if (hv.nearest_series) |s_idx| {
            if (s_idx < self.layers.len) {
                if (self.layers[s_idx].seriesOf()) |s| {
                    highlight_color = s.color;
                    if (s.name.len > 0) series_name = s.name;
                    if (std.math.isFinite(hv.nearest_y) and hv.nearest_y >= y_dom[0] and hv.nearest_y <= y_dom[1]) {
                        highlight_row = dataToCellY(hv.nearest_y, y_dom, pr.h);
                    }
                }
            }
        }

        // Dim vertical crosshair rule along `hv.cell_x`
        try commands.append(allocator, .{ .set_style = self.crosshair_style });
        var cy: u16 = 0;
        while (cy < pr.h) : (cy += 1) {
            if (highlight_row != null and highlight_row.? == cy) continue;
            try commands.append(allocator, .{ .move_cursor = .{ .x = hv.cell_x, .y = pr.y + cy } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "│" } });
        }

        // Highlighted nearest point dot
        if (highlight_row) |hrow| {
            try commands.append(allocator, .{ .set_style = .{
                .fg = highlight_color.toStyleColor(),
                .bold = true,
            } });
            try commands.append(allocator, .{ .move_cursor = .{ .x = hv.cell_x, .y = pr.y + hrow } });
            try commands.append(allocator, .{ .draw_text = .{ .text = "●" } });
        }

        // Compact cell readout badge
        const display_y = if (hv.nearest_series != null and std.math.isFinite(hv.nearest_y))
            hv.nearest_y
        else
            hv.data_y;
        const readout = if (series_name) |sname|
            self.allocLabelFmt(" {s} x:{d:.2} y:{d:.2} ", .{ sname, hv.data_x, display_y })
        else
            self.allocLabelFmt(" x:{d:.2} y:{d:.2} ", .{ hv.data_x, display_y });

        if (readout.len > 0) {
            const fit = layout.utf8BytesForColumns(readout, pr.w);
            if (fit > 0) {
                const shown = readout[0..fit];
                const cols = layout.utf8ColumnCount(shown);
                // Place to the right of crosshair if space allows, otherwise flip left.
                var rx: u16 = if (hv.cell_x +| 2 +| cols <= pr.right())
                    hv.cell_x + 2
                else if (hv.cell_x >= pr.x +| cols +| 1)
                    hv.cell_x - cols - 1
                else
                    pr.x;
                if (rx +| cols > pr.right()) {
                    rx = pr.x + (pr.w -| cols);
                }
                const ry: u16 = if (highlight_row) |hrow| pr.y + hrow else hv.cell_y;

                try commands.append(allocator, .{ .set_style = self.readout_style });
                try commands.append(allocator, .{ .move_cursor = .{ .x = rx, .y = ry } });
                try commands.append(allocator, .{ .draw_text = .{ .text = shown } });
            }
        }

        try commands.append(allocator, .reset_attributes);
    }

    fn hasNamedVisibleSeries(self: *const Plot) bool {
        for (self.layers) |layer| {
            const s = layer.seriesOf() orelse continue;
            if (s.visible and s.name.len > 0) return true;
        }
        return false;
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Pure Math, Scale, Decimation & Formatting Helpers
// ─────────────────────────────────────────────────────────────────────────────

inline fn rgbToRgba(c: Rgb) Rgba {
    return Rgba.rgb(c.r, c.g, c.b);
}

fn makeAreaFillColor(c: Rgb, alpha: f32) Rgba {
    const a_clamped = std.math.clamp(alpha, 0.0, 1.0);
    // Modulate RGB slightly by alpha so encoders that inspect RGB directly
    // (half_block, quadrant, shade, ascii) render a visibly softer fill under
    // the crisp opaque top stroke, while alpha still participates in blending.
    const shade = 0.25 + 0.55 * a_clamped;
    const r: u8 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(c.r)) * shade), 0.0, 255.0));
    const g: u8 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(c.g)) * shade), 0.0, 255.0));
    const b: u8 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(c.b)) * shade), 0.0, 255.0));
    const a: u8 = @max(@as(u8, 1), @as(u8, @intFromFloat(std.math.clamp(@round(a_clamped * 255.0), 0.0, 255.0))));
    return Rgba.rgba(r, g, b, a);
}

fn isValidDomain(d: [2]f64) bool {
    return std.math.isFinite(d[0]) and std.math.isFinite(d[1]) and d[1] > d[0];
}

fn computeAutoDomain(layers: []const Layer, comptime axis: Axis) [2]f64 {
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);

    for (layers) |layer| {
        switch (layer) {
            .line => |l| {
                if (l.series.visible) expandBoundsFromSeries(l.series, axis, &lo, &hi);
            },
            .area => |a| {
                if (a.series.visible) expandBoundsFromSeries(a.series, axis, &lo, &hi);
            },
            .scatter => |s| {
                if (s.series.visible) expandBoundsFromSeries(s.series, axis, &lo, &hi);
            },
            .rule_y => |r| {
                if (axis == .y and std.math.isFinite(r.value)) {
                    lo = @min(lo, r.value);
                    hi = @max(hi, r.value);
                }
            },
            .rule_x => |r| {
                if (axis == .x and std.math.isFinite(r.value)) {
                    lo = @min(lo, r.value);
                    hi = @max(hi, r.value);
                }
            },
        }
    }

    if (!std.math.isFinite(lo) or !std.math.isFinite(hi)) {
        return .{ 0.0, 1.0 };
    }

    if (hi - lo <= 1e-12) {
        const pad = @max(@abs(lo) * 0.1, 1.0);
        return .{ lo - pad, hi + pad };
    }

    if (axis == .y) {
        // Give Y a subtle 5% headroom so peaks/valleys don't clip the border.
        const pad = (hi - lo) * 0.05;
        return .{ lo - pad, hi + pad };
    }

    return .{ lo, hi };
}

fn expandBoundsFromSeries(s: PlotSeries, comptime axis: Axis, lo: *f64, hi: *f64) void {
    const n = s.len();
    for (0..n) |i| {
        const xv = s.xAt(i);
        const yv = s.yAt(i);
        if (!std.math.isFinite(xv) or !std.math.isFinite(yv)) continue;
        const v = if (axis == .x) xv else yv;
        if (v < lo.*) lo.* = v;
        if (v > hi.*) hi.* = v;
    }
}

/// Heckbert's "Nice Numbers for Graph Labels" (Graphics Gems, 1990).
pub fn niceNum(range: f64, round: bool) f64 {
    if (!std.math.isFinite(range) or range <= 0.0) return 1.0;
    const exp = @floor(@log10(range));
    const pow10 = std.math.pow(f64, 10.0, exp);
    const frac = range / pow10;
    const nice_frac: f64 = if (round) blk: {
        if (frac < 1.5) break :blk 1.0;
        if (frac < 3.0) break :blk 2.0;
        if (frac < 7.0) break :blk 5.0;
        break :blk 10.0;
    } else blk: {
        if (frac <= 1.0) break :blk 1.0;
        if (frac <= 2.0) break :blk 2.0;
        if (frac <= 5.0) break :blk 5.0;
        break :blk 10.0;
    };
    return nice_frac * pow10;
}

fn formatScaled(buf: []u8, val: f64, suffix: []const u8) []const u8 {
    var num_buf: [48]u8 = undefined;
    const num_raw = std.fmt.bufPrint(&num_buf, "{d:.1}", .{val}) catch return "?";
    const trimmed = trimTrailingZeros(num_raw);
    return std.fmt.bufPrint(buf, "{s}{s}", .{ trimmed, suffix }) catch "?";
}

fn trimTrailingZeros(s: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, s, '.') == null) return s;
    var end = s.len;
    while (end > 0 and s[end - 1] == '0') {
        end -= 1;
    }
    if (end > 0 and s[end - 1] == '.') {
        end -= 1;
    }
    return s[0..end];
}

fn dataToPxI32(value: f64, domain: [2]f64, px_extent: u16, invert: bool) i32 {
    if (px_extent <= 1) return 0;
    const span = domain[1] - domain[0];
    if (!std.math.isFinite(span) or span <= 0.0) return 0;
    const t = if (invert)
        (domain[1] - value) / span
    else
        (value - domain[0]) / span;
    const scaled = t * @as(f64, @floatFromInt(px_extent - 1));
    const clamped = std.math.clamp(scaled, -32768.0, 32768.0);
    return @intFromFloat(@round(clamped));
}

fn dataToCellX(value: f64, x_dom: [2]f64, plot_w: u16) u16 {
    if (plot_w <= 1) return 0;
    const span = x_dom[1] - x_dom[0];
    if (!std.math.isFinite(span) or span <= 0.0) return 0;
    const t = std.math.clamp((value - x_dom[0]) / span, 0.0, 1.0);
    return @intFromFloat(@round(t * @as(f64, @floatFromInt(plot_w - 1))));
}

fn dataToCellY(value: f64, y_dom: [2]f64, plot_h: u16) u16 {
    if (plot_h <= 1) return 0;
    const span = y_dom[1] - y_dom[0];
    if (!std.math.isFinite(span) or span <= 0.0) return 0;
    const t = std.math.clamp((y_dom[1] - value) / span, 0.0, 1.0);
    return @intFromFloat(@round(t * @as(f64, @floatFromInt(plot_h - 1))));
}

fn isMonotonicX(s: PlotSeries, n: usize) bool {
    if (s.xs == null) return true;
    if (n <= 1) return true;
    const xs = s.xs.?;
    // Spot-check monotonicity (fast O(1) sample for huge arrays, full check for small ones)
    if (n <= 64) {
        var prev = xs[0];
        for (1..n) |i| {
            if (std.math.isFinite(prev) and std.math.isFinite(xs[i]) and xs[i] < prev) {
                return false;
            }
            if (std.math.isFinite(xs[i])) prev = xs[i];
        }
        return true;
    }
    const step = n / 32;
    var prev = xs[0];
    var i: usize = step;
    while (i < n) : (i += step) {
        if (std.math.isFinite(prev) and std.math.isFinite(xs[i]) and xs[i] < prev) {
            return false;
        }
        if (std.math.isFinite(xs[i])) prev = xs[i];
    }
    if (std.math.isFinite(prev) and std.math.isFinite(xs[n - 1]) and xs[n - 1] < prev) {
        return false;
    }
    return true;
}

fn lowerBoundX(s: PlotSeries, n: usize, target: f64) usize {
    var lo: usize = 0;
    var hi: usize = n;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const xv = s.xAt(mid);
        if (!std.math.isFinite(xv) or xv < target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

fn upperBoundX(s: PlotSeries, n: usize, target: f64) usize {
    var lo: usize = 0;
    var hi: usize = n;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const xv = s.xAt(mid);
        if (!std.math.isFinite(xv) or xv <= target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

fn interpolateAreaColumns(
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    base_y: i32,
    col_has: []bool,
    col_y: []i32,
) void {
    const w_i32: i32 = @intCast(col_has.len);
    const min_x = @max(@min(x0, x1), 0);
    const max_x = @min(@max(x0, x1), w_i32 - 1);
    if (min_x > max_x) return;

    if (x0 == x1) {
        const ucol: usize = @intCast(min_x);
        const farthest = if (@abs(y0 - base_y) >= @abs(y1 - base_y)) y0 else y1;
        if (!col_has[ucol] or @abs(farthest - base_y) > @abs(col_y[ucol] - base_y)) {
            col_has[ucol] = true;
            col_y[ucol] = farthest;
        }
        return;
    }

    const dx_f: f64 = @floatFromInt(x1 - x0);
    const dy_f: f64 = @floatFromInt(y1 - y0);
    var cx = min_x;
    while (cx <= max_x) : (cx += 1) {
        const t = @as(f64, @floatFromInt(cx - x0)) / dx_f;
        const iy: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(y0)) + dy_f * t));
        const ucol: usize = @intCast(cx);
        if (!col_has[ucol] or @abs(iy - base_y) > @abs(col_y[ucol] - base_y)) {
            col_has[ucol] = true;
            col_y[ucol] = iy;
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

fn verifyCommandsWithinBounds(commands: []const DrawCommand, w: u16, h: u16) !void {
    if (w == 0 or h == 0) {
        try std.testing.expectEqual(@as(usize, 0), commands.len);
        return;
    }

    var cur_x: u16 = 0;
    var cur_y: u16 = 0;
    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                try std.testing.expect(pos.x < w);
                try std.testing.expect(pos.y < h);
                cur_x = pos.x;
                cur_y = pos.y;
            },
            .draw_text => |t| {
                const cols = layout.utf8ColumnCount(t.text);
                try std.testing.expect(cols > 0);
                try std.testing.expect(cur_x + cols <= w);
                try std.testing.expect(cur_y < h);
                cur_x += cols;
            },
            .set_style, .reset_attributes => {},
            else => return error.UnexpectedDrawCommand,
        }
    }
}

fn countOpaquePixels(surf: *const Surface) usize {
    var count: usize = 0;
    for (surf.pixels) |p| {
        if (p.a > 0) count += 1;
    }
    return count;
}

test "Plot all 5 encoders and encoder cycling with zero leaks" {
    const ys = [_]f64{ 10, 25, 18, 42, 35, 60, 52, 78, 65, 90 };
    const layers = [_]Layer{
        .{ .line = .{
            .series = .{
                .name = "cpu",
                .ys = &ys,
                .color = Rgb.fromHex(0x33FF88),
            },
        } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .title = "System Load",
        .layers = &layers,
    });
    defer plot.deinit();

    // Default encoder is braille; test full forward & backward cycling
    try std.testing.expectEqual(Encoder.braille, plot.encoder);
    for (0..7) |_| {
        const before = plot.encoder;
        plot.nextEncoder();
        plot.prevEncoder();
        try std.testing.expectEqual(before, plot.encoder);
        plot.nextEncoder();
    }
    try std.testing.expectEqual(Encoder.braille, plot.encoder);

    const encoders = [_]Encoder{ .braille, .half_block, .quadrant, .sextant, .octant, .shade, .ascii };
    for (encoders) |enc| {
        plot.encoder = enc;
        const cmds = try plot.localWidget().view(.{ .w = 40, .h = 12 }, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsWithinBounds(cmds, 40, 12);
        try std.testing.expect(plot.last_layout.plot_rect.w > 0);
        try std.testing.expect(plot.last_layout.plot_rect.h > 0);
        try std.testing.expect(countOpaquePixels(&plot.surface) > 0);
    }
}

test "Plot degenerate sizes 0x0, 1x1, 2x2, 3x3, and narrow rects" {
    const ys = [_]f64{ 0, 50, 100 };
    const layers = [_]Layer{
        .{ .line = .{
            .series = .{
                .name = "sig",
                .ys = &ys,
                .color = Rgb.fromHex(0x00E5FF),
            },
        } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .title = "Tiny",
        .layers = &layers,
    });
    defer plot.deinit();

    const sizes = [_]Size{
        .{ .w = 0, .h = 0 },
        .{ .w = 0, .h = 5 },
        .{ .w = 5, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 2, .h = 2 },
        .{ .w = 3, .h = 3 },
        .{ .w = 4, .h = 4 },
        .{ .w = 6, .h = 5 },
    };

    for (sizes) |sz| {
        const cmds = try plot.localWidget().view(sz, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsWithinBounds(cmds, sz.w, sz.h);
    }
}

test "Plot empty, NaN, Inf, single-point, and constant series" {
    const empty_ys: [0]f64 = .{};
    const nan_ys = [_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
    const gap_ys = [_]f64{ 10.0, 20.0, std.math.nan(f64), 30.0, 40.0 };
    const flat_ys = [_]f64{ 42.0, 42.0, 42.0 };
    const single_ys = [_]f64{ 7.5 };

    const cases = [_][]const Layer{
        &.{},
        &.{.{ .line = .{ .series = .{ .name = "empty", .ys = &empty_ys, .color = Rgb.fromHex(0xFF0000) } } }},
        &.{.{ .area = .{ .series = .{ .name = "nan", .ys = &nan_ys, .color = Rgb.fromHex(0x00FF00) } } }},
        &.{.{ .line = .{ .series = .{ .name = "gap", .ys = &gap_ys, .color = Rgb.fromHex(0x00AAFF) } } }},
        &.{.{ .line = .{ .series = .{ .name = "flat", .ys = &flat_ys, .color = Rgb.fromHex(0xFFAA00) } } }},
        &.{.{ .scatter = .{ .series = .{ .name = "one", .ys = &single_ys, .color = Rgb.fromHex(0xFF55FF) } } }},
    };

    for (cases) |layers| {
        var plot = Plot.init(std.testing.allocator, .{
            .title = "Edge Case",
            .layers = layers,
        });
        defer plot.deinit();

        const cmds = try plot.localWidget().view(.{ .w = 32, .h = 10 }, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsWithinBounds(cmds, 32, 10);
    }
}

test "Plot renders line, step, area, scatter, rule_y, rule_x, and crosshair layers" {
    const xs = [_]f64{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    const y_area = [_]f64{ 20, 35, 30, 50, 45, 60, 55, 70, 62, 80 };
    const y_step = [_]f64{ 15, 15, 40, 40, 25, 25, 50, 50, 35, 35 };
    const y_scat = [_]f64{ 85, 60, 75, 40, 90, 50, 80, 30, 70, 95 };

    const layers = [_]Layer{
        .{ .area = .{
            .series = .{ .name = "mem", .xs = &xs, .ys = &y_area, .color = Rgb.fromHex(0x22CC88) },
            .fill_alpha = 0.35,
        } },
        .{ .line = .{
            .series = .{ .name = "step", .xs = &xs, .ys = &y_step, .color = Rgb.fromHex(0xFFAA22) },
            .step = true,
        } },
        .{ .scatter = .{
            .series = .{ .name = "peaks", .xs = &xs, .ys = &y_scat, .color = Rgb.fromHex(0xFF4477) },
        } },
        .{ .rule_y = .{ .value = 75.0, .color = Rgb.fromHex(0xFF3344), .label = "limit" } },
        .{ .rule_x = .{ .value = 5.0, .color = Rgb.fromHex(0x66AAFF), .label = "deploy" } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .encoder = .half_block,
        .title = "Multi-Layer",
        .layers = &layers,
        .y_domain = .{ 0.0, 100.0 },
    });
    defer plot.deinit();

    // First render populates `last_layout`
    const cmds1 = try plot.localWidget().view(.{ .w = 50, .h = 14 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds1);
    try verifyCommandsWithinBounds(cmds1, 50, 14);
    try std.testing.expect(countOpaquePixels(&plot.surface) > 20);

    // Hit-test center of plot area and render with crosshair enabled
    const pr = plot.last_layout.plot_rect;
    const hv = plot.hitTest(pr.x + pr.w / 2, pr.y + pr.h / 2) orelse return error.ExpectedHover;
    try std.testing.expect(hv.nearest_series != null);
    try std.testing.expect(hv.nearest_index != null);
    plot.hover = hv;

    const cmds2 = try plot.localWidget().view(.{ .w = 50, .h = 14 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds2);
    try verifyCommandsWithinBounds(cmds2, 50, 14);

    // Verify highlighted crosshair dot and rule labels were emitted in cell commands
    var saw_dot = false;
    var saw_limit = false;
    var saw_deploy = false;
    for (cmds2) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "●")) saw_dot = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "limit")) saw_limit = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "deploy")) saw_deploy = true;
        }
    }
    try std.testing.expect(saw_dot);
    try std.testing.expect(saw_limit);
    try std.testing.expect(saw_deploy);
}

test "Plot M4 decimation on 100k-point series preserves spikes and stays leak-free" {
    const n: usize = 100_000;
    const ys = try std.testing.allocator.alloc(f64, n);
    defer std.testing.allocator.free(ys);

    for (0..n) |i| {
        const t = @as(f64, @floatFromInt(i)) * 0.001;
        ys[i] = 50.0 + 20.0 * @sin(t);
    }
    // Inject a sharp spike in the middle
    ys[50_000] = 100.0;
    ys[50_001] = 0.0;

    const layers = [_]Layer{
        .{ .line = .{
            .series = .{ .name = "100k", .ys = ys, .color = Rgb.fromHex(0x33FF88) },
        } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .encoder = .braille,
        .layers = &layers,
        .y_domain = .{ 0.0, 100.0 },
    });
    defer plot.deinit();

    const cmds = try plot.localWidget().view(.{ .w = 60, .h = 15 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);
    try verifyCommandsWithinBounds(cmds, 60, 15);

    // Verify top (spike=100) and bottom (spike=0) pixels exist in the middle column
    const mid_px: u16 = plot.surface.width / 2;
    var saw_top = false;
    var saw_bot = false;
    for (mid_px -| 2..@min(mid_px + 3, plot.surface.width)) |x| {
        if (plot.surface.getPixel(@intCast(x), 0).a > 0) saw_top = true;
        if (plot.surface.getPixel(@intCast(x), plot.surface.height - 1).a > 0) saw_bot = true;
    }
    try std.testing.expect(saw_top);
    try std.testing.expect(saw_bot);
}

test "Plot hitTest, zoomX, and panX round-trip accuracy and clamping" {
    const xs = [_]f64{ 0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100 };
    const ys = [_]f64{ 0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100 };
    const layers = [_]Layer{
        .{ .line = .{
            .series = .{ .name = "diag", .xs = &xs, .ys = &ys, .color = Rgb.fromHex(0xFFFFFF) },
        } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .layers = &layers,
        .x_domain = .{ 0.0, 100.0 },
        .y_domain = .{ 0.0, 100.0 },
    });
    defer plot.deinit();

    const cmds = try plot.localWidget().view(.{ .w = 50, .h = 20 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    const pr = plot.last_layout.plot_rect;
    // Out-of-bounds cell returns null
    if (pr.x > 0) {
        try std.testing.expect(plot.hitTest(0, pr.y) == null);
    }
    try std.testing.expect(plot.hitTest(pr.right(), pr.y) == null);
    try std.testing.expect(plot.hitTest(pr.x, pr.bottom()) == null);

    // Top-left corner of plot_rect maps to (x=0, y=100)
    const tl = plot.hitTest(pr.x, pr.y) orelse return error.ExpectedHover;
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), tl.data_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), tl.data_y, 1e-6);

    // Bottom-right corner of plot_rect maps to (x=100, y=0)
    const br = plot.hitTest(pr.right() - 1, pr.bottom() - 1) orelse return error.ExpectedHover;
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), br.data_x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), br.data_y, 1e-6);

    // zoomX: zoom in 0.5x around 50 -> [25, 75], then zoom out 2.0x -> [0, 100]
    const limit = [2]f64{ 0.0, 100.0 };
    const zoomed = Plot.zoomX(.{ 0.0, 100.0 }, 50.0, 0.5, limit);
    try std.testing.expectApproxEqAbs(@as(f64, 25.0), zoomed[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 75.0), zoomed[1], 1e-6);

    const unzoomed = Plot.zoomX(zoomed, 50.0, 2.0, limit);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), unzoomed[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), unzoomed[1], 1e-6);

    // panX: shift right by 10 cells of 50-cell plot (+20% of span=50 -> +10), then back
    const panned = Plot.panX(zoomed, 10, 50, limit);
    try std.testing.expectApproxEqAbs(@as(f64, 35.0), panned[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 85.0), panned[1], 1e-6);

    const panned_back = Plot.panX(panned, -10, 50, limit);
    try std.testing.expectApproxEqAbs(zoomed[0], panned_back[0], 1e-6);
    try std.testing.expectApproxEqAbs(zoomed[1], panned_back[1], 1e-6);

    // panX clamps cleanly at limit boundaries while preserving span
    const clamped_hi = Plot.panX(zoomed, 500, 50, limit);
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), clamped_hi[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 100.0), clamped_hi[1], 1e-6);

    const clamped_lo = Plot.panX(zoomed, -500, 50, limit);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), clamped_lo[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 50.0), clamped_lo[1], 1e-6);
}

test "Plot integrates cleanly with LayoutNode.renderTree" {
    const ys = [_]f64{ 1, 4, 2, 8, 5, 7 };
    const layers = [_]Layer{
        .{ .line = .{ .series = .{ .name = "s", .ys = &ys, .color = Rgb.fromHex(0x33FF88) } } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .title = "Tree",
        .layers = &layers,
    });
    defer plot.deinit();

    const children = [_]LayoutNode{
        plot.nodeSized(.{ .w = .{ .fixed = 30 }, .h = .{ .fixed = 10 } }),
    };
    const root_node = LayoutNode.vbox(&children);

    const cmds = try layout.renderTree(&root_node, .{ .x = 4, .y = 2, .w = 40, .h = 15 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds);

    for (cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 4 and cmd.move_cursor.x < 34);
            try std.testing.expect(cmd.move_cursor.y >= 2 and cmd.move_cursor.y < 12);
        }
    }
}

test "Plot visibility toggle, negative/SI tick formatting, and crosshair edge flip" {
    const ys_hidden = [_]f64{ 0, 50, 100 };
    const ys_vis = [_]f64{ -25_000, 0, 15_000, 50_000 };
    const layers = [_]Layer{
        .{ .line = .{
            .series = .{
                .name = "hidden_series",
                .ys = &ys_hidden,
                .color = Rgb.fromHex(0xFF0000),
                .visible = false,
            },
        } },
        .{ .area = .{
            .series = .{
                .name = "visible_si",
                .ys = &ys_vis,
                .color = Rgb.fromHex(0x33FF88),
                .visible = true,
            },
        } },
    };

    var plot = Plot.init(std.testing.allocator, .{
        .encoder = .braille,
        .title = "SI & Visibility",
        .layers = &layers,
        .show_grid = false,
        .show_legend = true,
    });
    defer plot.deinit();

    // First render to populate layout
    const cmds1 = try plot.localWidget().view(.{ .w = 48, .h = 12 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds1);
    try verifyCommandsWithinBounds(cmds1, 48, 12);

    // Hidden series must not appear in legend; visible series must appear
    var saw_hidden = false;
    var saw_visible = false;
    for (cmds1) |cmd| {
        if (cmd == .draw_text) {
            if (std.mem.eql(u8, cmd.draw_text.text, "hidden_series")) saw_hidden = true;
            if (std.mem.eql(u8, cmd.draw_text.text, "visible_si")) saw_visible = true;
        }
    }
    try std.testing.expect(!saw_hidden);
    try std.testing.expect(saw_visible);

    // Hit-test near right edge of plot_rect: must snap to layer 1 (not hidden layer 0)
    const pr = plot.last_layout.plot_rect;
    const hv = plot.hitTest(pr.right() - 1, pr.y) orelse return error.ExpectedHover;
    try std.testing.expectEqual(@as(?usize, 1), hv.nearest_series);

    // Render with crosshair at right edge (exercises readout left-flip)
    plot.hover = hv;
    const cmds2 = try plot.localWidget().view(.{ .w = 48, .h = 12 }, std.testing.allocator);
    defer std.testing.allocator.free(cmds2);
    try verifyCommandsWithinBounds(cmds2, 48, 12);

    // Verify Heckbert niceNum boundaries
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), niceNum(1.0, false), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), niceNum(1.5, false), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 5.0), niceNum(3.2, false), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), niceNum(7.5, false), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), niceNum(0.0, true), 1e-9);
}
