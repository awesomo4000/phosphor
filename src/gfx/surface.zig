const std = @import("std");
const Allocator = std.mem.Allocator;

/// 32-bit RGBA pixel color with 8 bits per channel.
pub const Rgba = packed struct(u32) {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub const transparent: Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    pub const black: Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 255 };
    pub const white: Rgba = .{ .r = 255, .g = 255, .b = 255, .a = 255 };

    pub fn rgb(r: u8, g: u8, b: u8) Rgba {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    pub fn rgba(r: u8, g: u8, b: u8, a: u8) Rgba {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    /// Construct an opaque Rgba color from a 24-bit `0xRRGGBB` hex integer.
    pub fn fromHex(hex: u32) Rgba {
        return .{
            .r = @truncate((hex >> 16) & 0xFF),
            .g = @truncate((hex >> 8) & 0xFF),
            .b = @truncate(hex & 0xFF),
            .a = 255,
        };
    }

    /// Convert to a 24-bit `0xRRGGBB` hex integer.
    pub fn toHex(self: Rgba) u32 {
        return (@as(u32, self.r) << 16) | (@as(u32, self.g) << 8) | @as(u32, self.b);
    }

    /// Relative luminance (Rec. 709) in `[0.0, 1.0]`.
    pub fn luminance(self: Rgba) f32 {
        return (0.2126 * @as(f32, @floatFromInt(self.r)) +
            0.7152 * @as(f32, @floatFromInt(self.g)) +
            0.0722 * @as(f32, @floatFromInt(self.b))) / 255.0;
    }

    /// Porter-Duff source-over alpha blend (`src` over `dst`).
    pub fn blendOver(src: Rgba, dst: Rgba) Rgba {
        if (src.a == 0) return dst;
        if (src.a == 255 or dst.a == 0) return src;

        if (dst.a == 255) {
            const sa: u32 = src.a;
            const inv: u32 = 255 - sa;
            return .{
                .r = @intCast((@as(u32, src.r) * sa + @as(u32, dst.r) * inv + 127) / 255),
                .g = @intCast((@as(u32, src.g) * sa + @as(u32, dst.g) * inv + 127) / 255),
                .b = @intCast((@as(u32, src.b) * sa + @as(u32, dst.b) * inv + 127) / 255),
                .a = 255,
            };
        }

        const sa = @as(f32, @floatFromInt(src.a)) / 255.0;
        const da = @as(f32, @floatFromInt(dst.a)) / 255.0;
        const inv_sa = 1.0 - sa;
        const out_a = sa + da * inv_sa;
        if (out_a <= 0.0) return transparent;

        const r = (@as(f32, @floatFromInt(src.r)) * sa + @as(f32, @floatFromInt(dst.r)) * da * inv_sa) / out_a;
        const g = (@as(f32, @floatFromInt(src.g)) * sa + @as(f32, @floatFromInt(dst.g)) * da * inv_sa) / out_a;
        const b = (@as(f32, @floatFromInt(src.b)) * sa + @as(f32, @floatFromInt(dst.b)) * da * inv_sa) / out_a;

        return .{
            .r = @intFromFloat(std.math.clamp(@round(r), 0.0, 255.0)),
            .g = @intFromFloat(std.math.clamp(@round(g), 0.0, 255.0)),
            .b = @intFromFloat(std.math.clamp(@round(b), 0.0, 255.0)),
            .a = @intFromFloat(std.math.clamp(@round(out_a * 255.0), 0.0, 255.0)),
        };
    }
};

/// Reusable float depth buffer for z-buffered 3D triangle rasterization.
pub const DepthBuffer = struct {
    allocator: Allocator,
    width: u16 = 0,
    height: u16 = 0,
    values: []f32 = &.{},

    pub fn init(allocator: Allocator) DepthBuffer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *DepthBuffer) void {
        if (self.values.len > 0) {
            self.allocator.free(self.values);
        }
        self.values = &.{};
        self.width = 0;
        self.height = 0;
    }

    /// Resize the depth buffer. Performs zero reallocation when dimensions match.
    pub fn resize(self: *DepthBuffer, w: u16, h: u16) !void {
        if (w == self.width and h == self.height) return;

        const new_len: usize = @as(usize, w) * @as(usize, h);
        if (new_len == 0) {
            if (self.values.len > 0) {
                self.allocator.free(self.values);
                self.values = &.{};
            }
            self.width = w;
            self.height = h;
            return;
        }

        if (new_len != self.values.len) {
            const new_buf = try self.allocator.alloc(f32, new_len);
            if (self.values.len > 0) {
                self.allocator.free(self.values);
            }
            self.values = new_buf;
        }
        self.width = w;
        self.height = h;
        self.clear(std.math.inf(f32));
    }

    pub fn clear(self: *DepthBuffer, far_z: f32) void {
        @memset(self.values, far_z);
    }
};

/// Reusable 2D RGBA pixel surface with software rasterization primitives.
pub const Surface = struct {
    allocator: Allocator,
    width: u16 = 0,
    height: u16 = 0,
    pixels: []Rgba = &.{},

    pub fn init(allocator: Allocator) Surface {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Surface) void {
        if (self.pixels.len > 0) {
            self.allocator.free(self.pixels);
        }
        self.pixels = &.{};
        self.width = 0;
        self.height = 0;
    }

    /// Resize the surface to `w x h`. Performs zero reallocation when `w == width and h == height`.
    /// Handles zero dimensions cleanly.
    pub fn resize(self: *Surface, w: u16, h: u16) !void {
        if (w == self.width and h == self.height) return;

        const new_len: usize = @as(usize, w) * @as(usize, h);
        if (new_len == 0) {
            if (self.pixels.len > 0) {
                self.allocator.free(self.pixels);
                self.pixels = &.{};
            }
            self.width = w;
            self.height = h;
            return;
        }

        if (new_len != self.pixels.len) {
            const new_pixels = try self.allocator.alloc(Rgba, new_len);
            if (self.pixels.len > 0) {
                self.allocator.free(self.pixels);
            }
            self.pixels = new_pixels;
        }
        self.width = w;
        self.height = h;
        @memset(self.pixels, Rgba.transparent);
    }

    /// Fill the entire surface with `color`.
    pub fn clear(self: *Surface, color: Rgba) void {
        @memset(self.pixels, color);
    }

    /// Set a single pixel at `(x, y)` with bounds checking and alpha blending.
    /// Pixels with `a == 0` are skipped.
    pub fn setPixel(self: *Surface, x: i32, y: i32, color: Rgba) void {
        if (color.a == 0) return;
        if (x < 0 or y < 0 or x >= @as(i32, self.width) or y >= @as(i32, self.height)) return;

        const idx: usize = @as(usize, @intCast(y)) * @as(usize, self.width) + @as(usize, @intCast(x));
        if (color.a == 255) {
            self.pixels[idx] = color;
        } else {
            self.pixels[idx] = Rgba.blendOver(color, self.pixels[idx]);
        }
    }

    /// Read a pixel at `(x, y)`. Returns `Rgba.transparent` if out of bounds.
    pub fn getPixel(self: *const Surface, x: u16, y: u16) Rgba {
        if (x >= self.width or y >= self.height) return Rgba.transparent;
        const idx: usize = @as(usize, y) * @as(usize, self.width) + @as(usize, x);
        return self.pixels[idx];
    }

    /// Fill an axis-aligned rectangle `(x, y, w, h)` clipped to surface bounds.
    pub fn fillRect(self: *Surface, x: i32, y: i32, w: i32, h: i32, color: Rgba) void {
        if (w <= 0 or h <= 0 or color.a == 0 or self.width == 0 or self.height == 0) return;

        const sw: i64 = self.width;
        const sh: i64 = self.height;
        const x0: i64 = @max(@as(i64, x), 0);
        const y0: i64 = @max(@as(i64, y), 0);
        const x1: i64 = @min(@as(i64, x) + @as(i64, w), sw);
        const y1: i64 = @min(@as(i64, y) + @as(i64, h), sh);
        if (x0 >= x1 or y0 >= y1) return;

        const ux0: usize = @intCast(x0);
        const ux1: usize = @intCast(x1);
        const uy0: usize = @intCast(y0);
        const uy1: usize = @intCast(y1);
        const stride: usize = self.width;

        if (color.a == 255) {
            for (uy0..uy1) |py| {
                const row_start = py * stride;
                @memset(self.pixels[row_start + ux0 .. row_start + ux1], color);
            }
        } else {
            for (uy0..uy1) |py| {
                const row_start = py * stride;
                for (ux0..ux1) |px| {
                    const idx = row_start + px;
                    self.pixels[idx] = Rgba.blendOver(color, self.pixels[idx]);
                }
            }
        }
    }

    /// Draw a line from `(x0, y0)` to `(x1, y1)` using Bresenham's algorithm,
    /// with Cohen-Sutherland clipping so far-out-of-bounds coordinates stay fast.
    pub fn drawLine(self: *Surface, x0: i32, y0: i32, x1: i32, y1: i32, color: Rgba) void {
        if (color.a == 0 or self.width == 0 or self.height == 0) return;

        const max_x: i64 = @as(i64, self.width) - 1;
        const max_y: i64 = @as(i64, self.height) - 1;

        var ax: i64 = x0;
        var ay: i64 = y0;
        var bx: i64 = x1;
        var by: i64 = y1;

        if (!clipLine(&ax, &ay, &bx, &by, 0, 0, max_x, max_y)) return;

        var cx: i64 = ax;
        var cy: i64 = ay;
        const dx: i64 = @intCast(@abs(bx - ax));
        const dy: i64 = -@as(i64, @intCast(@abs(by - ay)));
        const sx: i64 = if (ax < bx) 1 else -1;
        const sy: i64 = if (ay < by) 1 else -1;
        var err: i64 = dx + dy;

        while (true) {
            self.setPixel(@intCast(cx), @intCast(cy), color);
            if (cx == bx and cy == by) break;
            const e2 = err * 2;
            if (e2 >= dy) {
                err += dy;
                cx += sx;
            }
            if (e2 <= dx) {
                err += dx;
                cy += sy;
            }
        }
    }

    /// Rasterize a filled triangle using barycentric coordinates, clamped to surface bounds.
    pub fn fillTriangle(
        self: *Surface,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        x2: f32,
        y2: f32,
        color: Rgba,
    ) void {
        if (color.a == 0 or self.width == 0 or self.height == 0) return;

        const area = edgeFunction(x0, y0, x1, y1, x2, y2);
        if (@abs(area) < 1e-6) return;

        const bounds = triangleBounds(x0, y0, x1, y1, x2, y2, self.width, self.height) orelse return;
        const inv_area = 1.0 / area;

        for (bounds.min_y..bounds.max_y + 1) |py| {
            const fy = @as(f32, @floatFromInt(py)) + 0.5;
            const row_start = py * @as(usize, self.width);
            for (bounds.min_x..bounds.max_x + 1) |px| {
                const fx = @as(f32, @floatFromInt(px)) + 0.5;
                const w0 = edgeFunction(x1, y1, x2, y2, fx, fy) * inv_area;
                const w1 = edgeFunction(x2, y2, x0, y0, fx, fy) * inv_area;
                const w2 = edgeFunction(x0, y0, x1, y1, fx, fy) * inv_area;
                if (w0 >= 0.0 and w1 >= 0.0 and w2 >= 0.0) {
                    const idx = row_start + px;
                    if (color.a == 255) {
                        self.pixels[idx] = color;
                    } else {
                        self.pixels[idx] = Rgba.blendOver(color, self.pixels[idx]);
                    }
                }
            }
        }
    }

    /// Rasterize a z-buffered filled triangle for 3D flat shading.
    /// Smaller `z` values are closer to the camera. Requires `zbuf.len >= width * height`.
    pub fn fillTriangleZ(
        self: *Surface,
        zbuf: []f32,
        x0: f32,
        y0: f32,
        z0: f32,
        x1: f32,
        y1: f32,
        z1: f32,
        x2: f32,
        y2: f32,
        z2: f32,
        color: Rgba,
    ) void {
        if (color.a == 0 or self.width == 0 or self.height == 0) return;
        const required: usize = @as(usize, self.width) * @as(usize, self.height);
        if (zbuf.len < required) return;

        const area = edgeFunction(x0, y0, x1, y1, x2, y2);
        if (@abs(area) < 1e-6) return;

        const bounds = triangleBounds(x0, y0, x1, y1, x2, y2, self.width, self.height) orelse return;
        const inv_area = 1.0 / area;

        for (bounds.min_y..bounds.max_y + 1) |py| {
            const fy = @as(f32, @floatFromInt(py)) + 0.5;
            const row_start = py * @as(usize, self.width);
            for (bounds.min_x..bounds.max_x + 1) |px| {
                const fx = @as(f32, @floatFromInt(px)) + 0.5;
                const w0 = edgeFunction(x1, y1, x2, y2, fx, fy) * inv_area;
                const w1 = edgeFunction(x2, y2, x0, y0, fx, fy) * inv_area;
                const w2 = edgeFunction(x0, y0, x1, y1, fx, fy) * inv_area;
                if (w0 >= 0.0 and w1 >= 0.0 and w2 >= 0.0) {
                    const z = w0 * z0 + w1 * z1 + w2 * z2;
                    const idx = row_start + px;
                    if (z < zbuf[idx]) {
                        zbuf[idx] = z;
                        if (color.a == 255) {
                            self.pixels[idx] = color;
                        } else {
                            self.pixels[idx] = Rgba.blendOver(color, self.pixels[idx]);
                        }
                    }
                }
            }
        }
    }
};

inline fn edgeFunction(ax: f32, ay: f32, bx: f32, by: f32, cx: f32, cy: f32) f32 {
    return (cx - ax) * (by - ay) - (cy - ay) * (bx - ax);
}

const TriBounds = struct {
    min_x: usize,
    max_x: usize,
    min_y: usize,
    max_y: usize,
};

fn triangleBounds(
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    x2: f32,
    y2: f32,
    width: u16,
    height: u16,
) ?TriBounds {
    if (width == 0 or height == 0) return null;

    const min_xf = @floor(@min(@min(x0, x1), x2));
    const max_xf = @ceil(@max(@max(x0, x1), x2));
    const min_yf = @floor(@min(@min(y0, y1), y2));
    const max_yf = @ceil(@max(@max(y0, y1), y2));

    const max_w_f = @as(f32, @floatFromInt(width - 1));
    const max_h_f = @as(f32, @floatFromInt(height - 1));

    if (max_xf < 0.0 or max_yf < 0.0 or min_xf > max_w_f or min_yf > max_h_f) return null;

    const clamped_min_x: usize = @intFromFloat(std.math.clamp(min_xf, 0.0, max_w_f));
    const clamped_max_x: usize = @intFromFloat(std.math.clamp(max_xf, 0.0, max_w_f));
    const clamped_min_y: usize = @intFromFloat(std.math.clamp(min_yf, 0.0, max_h_f));
    const clamped_max_y: usize = @intFromFloat(std.math.clamp(max_yf, 0.0, max_h_f));

    if (clamped_min_x > clamped_max_x or clamped_min_y > clamped_max_y) return null;

    return .{
        .min_x = clamped_min_x,
        .max_x = clamped_max_x,
        .min_y = clamped_min_y,
        .max_y = clamped_max_y,
    };
}

fn outCode(x: i64, y: i64, min_x: i64, min_y: i64, max_x: i64, max_y: i64) u4 {
    var code: u4 = 0;
    if (x < min_x) code |= 1;
    if (x > max_x) code |= 2;
    if (y < min_y) code |= 4;
    if (y > max_y) code |= 8;
    return code;
}

/// Cohen-Sutherland line clipping to `[min_x, max_x] x [min_y, max_y]`.
fn clipLine(
    x0: *i64,
    y0: *i64,
    x1: *i64,
    y1: *i64,
    min_x: i64,
    min_y: i64,
    max_x: i64,
    max_y: i64,
) bool {
    var code0 = outCode(x0.*, y0.*, min_x, min_y, max_x, max_y);
    var code1 = outCode(x1.*, y1.*, min_x, min_y, max_x, max_y);

    while (true) {
        if ((code0 | code1) == 0) return true;
        if ((code0 & code1) != 0) return false;

        const out_code = if (code0 != 0) code0 else code1;
        var nx: i64 = 0;
        var ny: i64 = 0;

        if ((out_code & 8) != 0) {
            // Above max_y
            nx = x0.* + @divTrunc((x1.* - x0.*) * (max_y - y0.*), (y1.* - y0.*));
            ny = max_y;
        } else if ((out_code & 4) != 0) {
            // Below min_y
            nx = x0.* + @divTrunc((x1.* - x0.*) * (min_y - y0.*), (y1.* - y0.*));
            ny = min_y;
        } else if ((out_code & 2) != 0) {
            // Right of max_x
            ny = y0.* + @divTrunc((y1.* - y0.*) * (max_x - x0.*), (x1.* - x0.*));
            nx = max_x;
        } else {
            // Left of min_x
            ny = y0.* + @divTrunc((y1.* - y0.*) * (min_x - x0.*), (x1.* - x0.*));
            nx = min_x;
        }

        if (out_code == code0) {
            x0.* = nx;
            y0.* = ny;
            code0 = outCode(x0.*, y0.*, min_x, min_y, max_x, max_y);
        } else {
            x1.* = nx;
            y1.* = ny;
            code1 = outCode(x1.*, y1.*, min_x, min_y, max_x, max_y);
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

test "Rgba hex, luminance, and alpha blending" {
    const c = Rgba.fromHex(0x123456);
    try std.testing.expectEqual(@as(u8, 0x12), c.r);
    try std.testing.expectEqual(@as(u8, 0x34), c.g);
    try std.testing.expectEqual(@as(u8, 0x56), c.b);
    try std.testing.expectEqual(@as(u8, 255), c.a);
    try std.testing.expectEqual(@as(u32, 0x123456), c.toHex());

    try std.testing.expectApproxEqAbs(@as(f32, 0.0), Rgba.black.luminance(), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), Rgba.white.luminance(), 1e-5);
    try std.testing.expectEqual(@as(u8, 0), Rgba.transparent.a);

    // 50% red over opaque black -> ~128 red
    const half_red = Rgba.rgba(255, 0, 0, 128);
    const blended = Rgba.blendOver(half_red, Rgba.black);
    try std.testing.expectEqual(@as(u8, 128), blended.r);
    try std.testing.expectEqual(@as(u8, 0), blended.g);
    try std.testing.expectEqual(@as(u8, 0), blended.b);
    try std.testing.expectEqual(@as(u8, 255), blended.a);

    // Transparent source leaves destination untouched
    try std.testing.expectEqual(c, Rgba.blendOver(Rgba.transparent, c));
}

test "Surface resize 0x0, 1x1, reuse without realloc, and deinit" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();

    // 0x0 operations must be safe
    try surf.resize(0, 0);
    surf.clear(Rgba.white);
    surf.setPixel(0, 0, Rgba.white);
    surf.fillRect(0, 0, 5, 5, Rgba.white);
    surf.drawLine(-5, -5, 5, 5, Rgba.white);
    surf.fillTriangle(0, 0, 5, 0, 0, 5, Rgba.white);
    try std.testing.expectEqual(Rgba.transparent, surf.getPixel(0, 0));

    // 1x1
    try surf.resize(1, 1);
    try std.testing.expectEqual(@as(usize, 1), surf.pixels.len);
    surf.setPixel(0, 0, Rgba.fromHex(0xFF00AA));
    try std.testing.expectEqual(Rgba.fromHex(0xFF00AA), surf.getPixel(0, 0));
    try std.testing.expectEqual(Rgba.transparent, surf.getPixel(1, 0));

    // Same-size resize does not reallocate (pointer stays identical)
    const ptr_before = surf.pixels.ptr;
    try surf.resize(1, 1);
    try std.testing.expectEqual(ptr_before, surf.pixels.ptr);
    try std.testing.expectEqual(Rgba.fromHex(0xFF00AA), surf.getPixel(0, 0));

    // Resize to 10x5, then back to 0x10 (zero area frees buffer)
    try surf.resize(10, 5);
    try std.testing.expectEqual(@as(usize, 50), surf.pixels.len);
    try surf.resize(0, 10);
    try std.testing.expectEqual(@as(usize, 0), surf.pixels.len);
}

test "Surface fillRect and out-of-bounds clipping" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(4, 4);
    surf.clear(Rgba.black);

    const red = Rgba.fromHex(0xFF0000);
    // Partially out-of-bounds rect (-1, -1, 3, 3) covers [0..2) x [0..2)
    surf.fillRect(-1, -1, 3, 3, red);

    try std.testing.expectEqual(red, surf.getPixel(0, 0));
    try std.testing.expectEqual(red, surf.getPixel(1, 1));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(2, 0));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(0, 2));

    // Completely out-of-bounds rect does nothing
    surf.fillRect(10, 10, 5, 5, Rgba.white);
    try std.testing.expectEqual(Rgba.black, surf.getPixel(3, 3));

    // Zero/negative size does nothing
    surf.fillRect(0, 0, 0, 4, Rgba.white);
    surf.fillRect(0, 0, -2, 4, Rgba.white);
    try std.testing.expectEqual(red, surf.getPixel(0, 0));
}

test "Surface drawLine Bresenham and clipping" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(5, 5);
    surf.clear(Rgba.black);

    const green = Rgba.fromHex(0x00FF00);
    // Main diagonal
    surf.drawLine(0, 0, 4, 4, green);
    for (0..5) |i| {
        const u: u16 = @intCast(i);
        try std.testing.expectEqual(green, surf.getPixel(u, u));
    }
    try std.testing.expectEqual(Rgba.black, surf.getPixel(0, 4));

    // Clipped line from far outside bounds through center
    const blue = Rgba.fromHex(0x0000FF);
    surf.drawLine(-1000, 2, 1000, 2, blue);
    for (0..5) |x| {
        try std.testing.expectEqual(blue, surf.getPixel(@intCast(x), 2));
    }
}

test "Surface fillTriangle and fillTriangleZ" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(8, 8);
    surf.clear(Rgba.black);

    const red = Rgba.fromHex(0xFF0000);
    const blue = Rgba.fromHex(0x0000FF);

    // Fill triangle covering upper-left region
    surf.fillTriangle(0.0, 0.0, 7.0, 0.0, 0.0, 7.0, red);
    try std.testing.expectEqual(red, surf.getPixel(1, 1));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(7, 7));

    // Z-buffered triangles: draw far blue first, then near red, then farther green
    var depth = DepthBuffer.init(std.testing.allocator);
    defer depth.deinit();
    try depth.resize(8, 8);
    surf.clear(Rgba.black);

    surf.fillTriangleZ(depth.values, 0, 0, 5.0, 8, 0, 5.0, 0, 8, 5.0, blue);
    try std.testing.expectEqual(blue, surf.getPixel(1, 1));

    // Closer triangle (z = 2.0) overwrites
    surf.fillTriangleZ(depth.values, 0, 0, 2.0, 8, 0, 2.0, 0, 8, 2.0, red);
    try std.testing.expectEqual(red, surf.getPixel(1, 1));

    // Farther triangle (z = 9.0) is rejected by depth buffer
    const green = Rgba.fromHex(0x00FF00);
    surf.fillTriangleZ(depth.values, 0, 0, 9.0, 8, 0, 9.0, 0, 8, 9.0, green);
    try std.testing.expectEqual(red, surf.getPixel(1, 1));
}
