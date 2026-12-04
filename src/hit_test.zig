//! Pure hit-testing helpers over layout rectangles and widget positions.

const std = @import("std");
const layout = @import("layout.zig");

pub const Rect = layout.Rect;
pub const WidgetPosition = layout.WidgetPosition;

/// Coordinates relative to a rectangle's top-left origin.
pub const LocalPos = struct {
    x: u16,
    y: u16,
};

/// Read-only view over the most recently rendered frame's widget bounding boxes.
/// Enables layout-driven mouse hit-testing in `update()` with zero hardcoded coordinates.
pub const HitMap = struct {
    positions: []const WidgetPosition = &.{},

    /// Return the topmost widget containing `(x, y)` along with its local coordinates.
    pub fn hit(self: HitMap, x: u16, y: u16) ?HitResult {
        return hitTest(self.positions, x, y);
    }

    /// Look up the rendered screen `Rect` for a specific widget pointer.
    pub fn boundsOf(self: HitMap, widget_ptr: *const anyopaque) ?Rect {
        return findWidgetBounds(self.positions, widget_ptr);
    }

    /// Return true if `(x, y)` falls inside the rendered bounds of `widget_ptr`.
    pub fn contains(self: HitMap, widget_ptr: *const anyopaque, x: u16, y: u16) bool {
        const bounds = self.boundsOf(widget_ptr) orelse return false;
        return @import("hit_test.zig").contains(bounds, x, y);
    }

    /// Convert screen `(x, y)` to widget-local coordinates if inside `widget_ptr`'s bounds.
    pub fn localPos(self: HitMap, widget_ptr: *const anyopaque, x: u16, y: u16) ?LocalPos {
        const bounds = self.boundsOf(widget_ptr) orelse return null;
        return toLocal(bounds, x, y);
    }

    /// Return the smallest-area widget `Rect` containing `(x, y)` (ignoring narrow
    /// `w < 4` sizer strips). Ideal for confining click-drag text selection to the
    /// exact leaf widget pane (`ChatView`, `AnsiLogView`, `Markdown`, `Table`, etc.)
    /// without bleeding across `SplitPane` dividers or `Box` borders.
    pub fn smallestBoundsAt(self: HitMap, x: u16, y: u16) ?Rect {
        var best: ?Rect = null;
        var best_area: u64 = std.math.maxInt(u64);
        for (self.positions) |pos| {
            if (pos.bounds.w < 4 or pos.bounds.h == 0) continue;
            if (!@import("hit_test.zig").contains(pos.bounds, x, y)) continue;
            const area: u64 = @as(u64, pos.bounds.w) * @as(u64, pos.bounds.h);
            if (area <= best_area) {
                best_area = area;
                best = pos.bounds;
            }
        }
        return best;
    }
};

threadlocal var current_positions: []const WidgetPosition = &.{};

/// Called by runtimes (`App`, `HotApp`, `TestApp`) after each frame render.
pub fn setCurrentPositions(positions: []const WidgetPosition) void {
    current_positions = positions;
}

/// Access the current frame's `HitMap` from `update()` without changing signatures.
pub fn current() HitMap {
    return .{ .positions = current_positions };
}

/// Result of hit-testing a point against rendered widget positions.
pub const HitResult = struct {
    widget_ptr: *anyopaque,
    bounds: Rect,
    local_x: u16,
    local_y: u16,
};

/// Returns true if `(x, y)` lies within `rect` (half-open `[x, x + w) x [y, y + h)`).
/// Overflow-safe for coordinates near `std.math.maxInt(u16)`.
pub fn contains(rect: Rect, x: u16, y: u16) bool {
    return x >= rect.x and
        y >= rect.y and
        (x - rect.x) < rect.w and
        (y - rect.y) < rect.h;
}

/// Converts screen coordinates `(x, y)` into coordinates local to `rect`.
/// Returns `null` if `(x, y)` is outside `rect`.
pub fn toLocal(rect: Rect, x: u16, y: u16) ?LocalPos {
    if (!contains(rect, x, y)) return null;
    return .{
        .x = x - rect.x,
        .y = y - rect.y,
    };
}

/// Finds the topmost (last-rendered) widget in `positions` whose bounds contain `(x, y)`.
/// Returns the matching widget pointer, its screen bounds, and local `(local_x, local_y)`.
pub fn hitTest(positions: []const WidgetPosition, x: u16, y: u16) ?HitResult {
    var i = positions.len;
    while (i > 0) {
        i -= 1;
        const pos = positions[i];
        if (toLocal(pos.bounds, x, y)) |local| {
            return .{
                .widget_ptr = pos.widget_ptr,
                .bounds = pos.bounds,
                .local_x = local.x,
                .local_y = local.y,
            };
        }
    }
    return null;
}

/// Looks up the rendered bounds for a specific widget pointer (topmost if present more than once).
pub fn findWidgetBounds(positions: []const WidgetPosition, widget_ptr: *const anyopaque) ?Rect {
    const target = @intFromPtr(widget_ptr);
    var i = positions.len;
    while (i > 0) {
        i -= 1;
        if (@intFromPtr(positions[i].widget_ptr) == target) {
            return positions[i].bounds;
        }
    }
    return null;
}

// ============================================================================
// Unit Tests
// ============================================================================

test "contains: interior, edges, outside, zero-size, and high coordinates" {
    const testing = std.testing;

    const r = Rect{ .x = 10, .y = 5, .w = 20, .h = 10 };

    // Corners inside
    try testing.expect(contains(r, 10, 5));
    try testing.expect(contains(r, 29, 5));
    try testing.expect(contains(r, 10, 14));
    try testing.expect(contains(r, 29, 14));
    try testing.expect(contains(r, 15, 10));

    // Just outside all four sides
    try testing.expect(!contains(r, 9, 5));
    try testing.expect(!contains(r, 10, 4));
    try testing.expect(!contains(r, 30, 5));
    try testing.expect(!contains(r, 10, 15));
    try testing.expect(!contains(r, 30, 15));

    // Zero width / zero height contain nothing
    try testing.expect(!contains(.{ .x = 5, .y = 5, .w = 0, .h = 10 }, 5, 5));
    try testing.expect(!contains(.{ .x = 5, .y = 5, .w = 10, .h = 0 }, 5, 5));
    try testing.expect(!contains(.{ .x = 0, .y = 0, .w = 0, .h = 0 }, 0, 0));

    // Overflow-safe near u16 max
    const max_u16 = std.math.maxInt(u16);
    const edge = Rect{ .x = max_u16 - 2, .y = max_u16 - 2, .w = 10, .h = 10 };
    try testing.expect(contains(edge, max_u16 - 2, max_u16 - 2));
    try testing.expect(contains(edge, max_u16, max_u16));
    try testing.expect(!contains(edge, max_u16 - 3, max_u16));
}

test "toLocal: translates interior points and rejects exterior" {
    const testing = std.testing;

    const r = Rect{ .x = 10, .y = 20, .w = 30, .h = 15 };

    try testing.expectEqual(@as(?LocalPos, .{ .x = 0, .y = 0 }), toLocal(r, 10, 20));
    try testing.expectEqual(@as(?LocalPos, .{ .x = 5, .y = 7 }), toLocal(r, 15, 27));
    try testing.expectEqual(@as(?LocalPos, .{ .x = 29, .y = 14 }), toLocal(r, 39, 34));
    try testing.expectEqual(@as(?LocalPos, null), toLocal(r, 9, 20));
    try testing.expectEqual(@as(?LocalPos, null), toLocal(r, 40, 20));
    try testing.expectEqual(@as(?LocalPos, null), toLocal(r, 10, 35));
}

test "hitTest: empty, non-overlapping, overlapping topmost, and zero-size overlay" {
    const testing = std.testing;

    try testing.expectEqual(@as(?HitResult, null), hitTest(&.{}, 0, 0));

    var w_bg: u8 = 1;
    var w_panel: u8 = 2;
    var w_button: u8 = 3;
    var w_empty: u8 = 4;

    const positions = [_]WidgetPosition{
        .{ .widget_ptr = &w_bg, .bounds = .{ .x = 0, .y = 0, .w = 80, .h = 24 } },
        .{ .widget_ptr = &w_panel, .bounds = .{ .x = 10, .y = 5, .w = 40, .h = 12 } },
        .{ .widget_ptr = &w_button, .bounds = .{ .x = 15, .y = 8, .w = 10, .h = 3 } },
        .{ .widget_ptr = &w_empty, .bounds = .{ .x = 15, .y = 8, .w = 0, .h = 3 } },
    };

    // Hit inside button (zero-size overlay on top is skipped; button wins over panel and bg)
    const hit_btn = hitTest(&positions, 17, 9).?;
    try testing.expectEqual(@as(*anyopaque, &w_button), hit_btn.widget_ptr);
    try testing.expectEqual(Rect{ .x = 15, .y = 8, .w = 10, .h = 3 }, hit_btn.bounds);
    try testing.expectEqual(@as(u16, 2), hit_btn.local_x);
    try testing.expectEqual(@as(u16, 1), hit_btn.local_y);

    // Hit inside panel but outside button
    const hit_panel = hitTest(&positions, 12, 6).?;
    try testing.expectEqual(@as(*anyopaque, &w_panel), hit_panel.widget_ptr);
    try testing.expectEqual(@as(u16, 2), hit_panel.local_x);
    try testing.expectEqual(@as(u16, 1), hit_panel.local_y);

    // Hit inside background only
    const hit_bg = hitTest(&positions, 2, 1).?;
    try testing.expectEqual(@as(*anyopaque, &w_bg), hit_bg.widget_ptr);
    try testing.expectEqual(@as(u16, 2), hit_bg.local_x);
    try testing.expectEqual(@as(u16, 1), hit_bg.local_y);

    // Miss outside all widgets
    try testing.expectEqual(@as(?HitResult, null), hitTest(&positions, 80, 24));
}

test "findWidgetBounds: locates widgets and returns null when absent" {
    const testing = std.testing;

    var w1: u8 = 1;
    var w2: u8 = 2;
    var w3: u8 = 3;

    const positions = [_]WidgetPosition{
        .{ .widget_ptr = &w1, .bounds = .{ .x = 0, .y = 0, .w = 10, .h = 5 } },
        .{ .widget_ptr = &w2, .bounds = .{ .x = 10, .y = 0, .w = 20, .h = 5 } },
        .{ .widget_ptr = &w1, .bounds = .{ .x = 5, .y = 5, .w = 12, .h = 4 } },
    };

    try testing.expectEqual(@as(?Rect, null), findWidgetBounds(&.{}, &w1));
    try testing.expectEqual(@as(?Rect, null), findWidgetBounds(&positions, &w3));
    try testing.expectEqual(@as(?Rect, .{ .x = 10, .y = 0, .w = 20, .h = 5 }), findWidgetBounds(&positions, &w2));
    // Duplicate widget_ptr returns topmost entry
    try testing.expectEqual(@as(?Rect, .{ .x = 5, .y = 5, .w = 12, .h = 4 }), findWidgetBounds(&positions, &w1));
}
