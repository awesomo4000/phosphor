//! 2D Vector Shape Drawing Library on `*Surface`.
//!
//! All primitives are bounds-checked, alpha-blended (SrcOver), and safe on
//! negative/off-screen coordinates as well as degenerate `0x0..3x3` surfaces.
//! Zero heap allocations.

const std = @import("std");
const surface_mod = @import("surface.zig");
const gradient_mod = @import("../gradient.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
pub const Gradient = gradient_mod.Gradient;
pub const Rgb = gradient_mod.Rgb;

/// 2D floating-point vertex used by polygon and curve primitives.
pub const Point = struct {
    x: f32,
    y: f32,
};

/// Maximum number of vertices processed by `fillPolygon` using stack storage.
pub const MAX_POLYGON_VERTICES: usize = 64;

/// Alpha-composite a single pixel onto `surface` at `(x, y)` using SrcOver blending.
/// Bounds-checked with fast paths for `a == 0` and `a == 255`.
pub fn blendPixel(surface: *Surface, x: i32, y: i32, color: Rgba) void {
    if (color.a == 0) return;
    if (x < 0 or y < 0 or x >= @as(i32, surface.width) or y >= @as(i32, surface.height)) return;

    const idx: usize = @as(usize, @intCast(y)) * @as(usize, surface.width) + @as(usize, @intCast(x));
    if (color.a == 255) {
        surface.pixels[idx] = color;
    } else {
        surface.pixels[idx] = Rgba.blendOver(color, surface.pixels[idx]);
    }
}

inline fn blendPixelI64(surface: *Surface, x: i64, y: i64, color: Rgba) void {
    if (color.a == 0) return;
    if (x < 0 or y < 0 or x >= @as(i64, surface.width) or y >= @as(i64, surface.height)) return;

    const idx: usize = @as(usize, @intCast(y)) * @as(usize, surface.width) + @as(usize, @intCast(x));
    if (color.a == 255) {
        surface.pixels[idx] = color;
    } else {
        surface.pixels[idx] = Rgba.blendOver(color, surface.pixels[idx]);
    }
}

/// Fill a horizontal pixel span `[x0, x1_excl)` on row `y`, clipped to surface bounds.
fn fillSpan(surface: *Surface, x0: i64, x1_excl: i64, y: i64, color: Rgba) void {
    if (color.a == 0 or surface.width == 0 or surface.height == 0) return;
    if (y < 0 or y >= @as(i64, surface.height)) return;

    const cx0: i64 = @max(x0, 0);
    const cx1: i64 = @min(x1_excl, @as(i64, surface.width));
    if (cx0 >= cx1) return;

    const row_start: usize = @as(usize, @intCast(y)) * @as(usize, surface.width);
    const ux0: usize = @intCast(cx0);
    const ux1: usize = @intCast(cx1);

    if (color.a == 255) {
        @memset(surface.pixels[row_start + ux0 .. row_start + ux1], color);
    } else {
        for (ux0..ux1) |px| {
            const idx = row_start + px;
            surface.pixels[idx] = Rgba.blendOver(color, surface.pixels[idx]);
        }
    }
}

/// Fill a vertical pixel span `[y0, y1_excl)` on column `x`, clipped to surface bounds.
fn fillVSpan(surface: *Surface, x: i64, y0: i64, y1_excl: i64, color: Rgba) void {
    if (color.a == 0 or surface.width == 0 or surface.height == 0) return;
    if (x < 0 or x >= @as(i64, surface.width)) return;

    const cy0: i64 = @max(y0, 0);
    const cy1: i64 = @min(y1_excl, @as(i64, surface.height));
    if (cy0 >= cy1) return;

    const ux: usize = @intCast(x);
    const stride: usize = surface.width;
    const uy0: usize = @intCast(cy0);
    const uy1: usize = @intCast(cy1);

    if (color.a == 255) {
        for (uy0..uy1) |py| {
            surface.pixels[py * stride + ux] = color;
        }
    } else {
        for (uy0..uy1) |py| {
            const idx = py * stride + ux;
            surface.pixels[idx] = Rgba.blendOver(color, surface.pixels[idx]);
        }
    }
}

/// Fill an axis-aligned rectangle `(x, y, w, h)` clipped to surface bounds.
pub fn fillRect(surface: *Surface, x: i32, y: i32, w: i32, h: i32, color: Rgba) void {
    surface.fillRect(x, y, w, h, color);
}

/// Draw a 1-pixel axis-aligned rectangle outline `(x, y, w, h)` without double-blending corners.
pub fn drawRect(surface: *Surface, x: i32, y: i32, w: i32, h: i32, color: Rgba) void {
    if (w <= 0 or h <= 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;

    const x0: i64 = x;
    const y0: i64 = y;
    const x1: i64 = x0 + @as(i64, w);
    const y1: i64 = y0 + @as(i64, h);

    // Top edge
    fillSpan(surface, x0, x1, y0, color);
    // Bottom edge (if height > 1)
    if (h > 1) {
        fillSpan(surface, x0, x1, y1 - 1, color);
    }
    // Left and right interior edges (if height > 2)
    if (h > 2) {
        fillVSpan(surface, x0, y0 + 1, y1 - 1, color);
        if (w > 1) {
            fillVSpan(surface, x1 - 1, y0 + 1, y1 - 1, color);
        }
    }
}

/// Fill a rounded rectangle `(x, y, w, h)` with corner radius `radius`.
pub fn fillRoundedRect(surface: *Surface, x: i32, y: i32, w: i32, h: i32, radius: i32, color: Rgba) void {
    if (w <= 0 or h <= 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;

    const max_r = @min(@divTrunc(w, 2), @divTrunc(h, 2));
    const r = @min(radius, max_r);
    if (r <= 0) {
        fillRect(surface, x, y, w, h, color);
        return;
    }

    const x0: i64 = x;
    const y0: i64 = y;
    const w64: i64 = w;
    const h64: i64 = h;
    const r64: i64 = r;

    const vis_y0: i64 = @max(y0, 0);
    const vis_y1: i64 = @min(y0 + h64, @as(i64, surface.height));
    if (vis_y0 >= vis_y1) return;

    const r_f: f64 = @floatFromInt(r);
    const r_sq: f64 = r_f * r_f;

    var py: i64 = vis_y0;
    while (py < vis_y1) : (py += 1) {
        const local_y = py - y0;
        var inset: i64 = 0;

        if (local_y < r64) {
            const cy_dist = (r_f - 0.5) - @as(f64, @floatFromInt(local_y));
            const dx = @sqrt(@max(0.0, r_sq - cy_dist * cy_dist));
            inset = @max(@as(i64, 0), r64 - @as(i64, @intFromFloat(@floor(dx + 0.5))));
        } else if (local_y >= h64 - r64) {
            const from_bottom = (h64 - 1) - local_y;
            const cy_dist = (r_f - 0.5) - @as(f64, @floatFromInt(from_bottom));
            const dx = @sqrt(@max(0.0, r_sq - cy_dist * cy_dist));
            inset = @max(@as(i64, 0), r64 - @as(i64, @intFromFloat(@floor(dx + 0.5))));
        }

        fillSpan(surface, x0 + inset, x0 + w64 - inset, py, color);
    }
}

/// Draw a 1-pixel circle outline centered at `(cx, cy)` with radius `r` using the midpoint circle algorithm.
pub fn drawCircle(surface: *Surface, cx: i32, cy: i32, r: i32, color: Rgba) void {
    if (r < 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;
    if (r == 0) {
        blendPixel(surface, cx, cy, color);
        return;
    }

    const cx64: i64 = cx;
    const cy64: i64 = cy;
    const r64: i64 = r;
    if (cx64 + r64 < 0 or cy64 + r64 < 0 or cx64 - r64 >= @as(i64, surface.width) or cy64 - r64 >= @as(i64, surface.height)) {
        return;
    }

    var x: i64 = r64;
    var y: i64 = 0;
    var err: i64 = 1 - x;

    while (x >= y) {
        blendPixelI64(surface, cx64 + x, cy64 + y, color);
        blendPixelI64(surface, cx64 - x, cy64 + y, color);
        if (y != 0) {
            blendPixelI64(surface, cx64 + x, cy64 - y, color);
            blendPixelI64(surface, cx64 - x, cy64 - y, color);
        }
        if (x != y) {
            blendPixelI64(surface, cx64 + y, cy64 + x, color);
            blendPixelI64(surface, cx64 + y, cy64 - x, color);
            if (y != 0) {
                blendPixelI64(surface, cx64 - y, cy64 + x, color);
                blendPixelI64(surface, cx64 - y, cy64 - x, color);
            }
        }

        y += 1;
        if (err < 0) {
            err += 2 * y + 1;
        } else {
            x -= 1;
            err += 2 * (y - x) + 1;
        }
    }
}

/// Fill a solid circle centered at `(cx, cy)` with radius `r`.
pub fn fillCircle(surface: *Surface, cx: i32, cy: i32, r: i32, color: Rgba) void {
    if (r < 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;
    if (r == 0) {
        blendPixel(surface, cx, cy, color);
        return;
    }

    const cx64: i64 = cx;
    const cy64: i64 = cy;
    const r64: i64 = r;
    const vis_y0: i64 = @max(cy64 - r64, 0);
    const vis_y1: i64 = @min(cy64 + r64, @as(i64, surface.height) - 1);
    if (vis_y0 > vis_y1) return;

    const r_sq: f64 = @as(f64, @floatFromInt(r64)) * @as(f64, @floatFromInt(r64));

    var py: i64 = vis_y0;
    while (py <= vis_y1) : (py += 1) {
        const dy: f64 = @floatFromInt(py - cy64);
        const rem = r_sq - dy * dy;
        if (rem >= 0.0) {
            const dx: i64 = @intFromFloat(@floor(@sqrt(rem)));
            fillSpan(surface, cx64 - dx, cx64 + dx + 1, py, color);
        }
    }
}

fn plotEllipse4(surface: *Surface, cx: i64, cy: i64, x: i64, y: i64, color: Rgba) void {
    blendPixelI64(surface, cx + x, cy + y, color);
    if (x != 0) {
        blendPixelI64(surface, cx - x, cy + y, color);
    }
    if (y != 0) {
        blendPixelI64(surface, cx + x, cy - y, color);
        if (x != 0) {
            blendPixelI64(surface, cx - x, cy - y, color);
        }
    }
}

/// Draw a 1-pixel ellipse outline centered at `(cx, cy)` with radii `(rx, ry)`.
pub fn drawEllipse(surface: *Surface, cx: i32, cy: i32, rx: i32, ry: i32, color: Rgba) void {
    if (rx < 0 or ry < 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;

    const cx64: i64 = cx;
    const cy64: i64 = cy;
    const rx64: i64 = rx;
    const ry64: i64 = ry;

    if (rx64 == 0 and ry64 == 0) {
        blendPixel(surface, cx, cy, color);
        return;
    }
    if (rx64 == 0) {
        fillVSpan(surface, cx64, cy64 - ry64, cy64 + ry64 + 1, color);
        return;
    }
    if (ry64 == 0) {
        fillSpan(surface, cx64 - rx64, cx64 + rx64 + 1, cy64, color);
        return;
    }

    if (cx64 + rx64 < 0 or cy64 + ry64 < 0 or cx64 - rx64 >= @as(i64, surface.width) or cy64 - ry64 >= @as(i64, surface.height)) {
        return;
    }

    const rx_f: f64 = @floatFromInt(rx64);
    const ry_f: f64 = @floatFromInt(ry64);
    const rx2: f64 = rx_f * rx_f;
    const ry2: f64 = ry_f * ry_f;

    var x: i64 = 0;
    var y: i64 = ry64;
    var dx: f64 = 0.0;
    var dy: f64 = 2.0 * rx2 * @as(f64, @floatFromInt(y));

    // Region 1
    var d1: f64 = ry2 - (rx2 * ry_f) + (0.25 * rx2);
    while (dx < dy) {
        plotEllipse4(surface, cx64, cy64, x, y, color);
        if (d1 < 0.0) {
            x += 1;
            dx += 2.0 * ry2;
            d1 += dx + ry2;
        } else {
            x += 1;
            y -= 1;
            dx += 2.0 * ry2;
            dy -= 2.0 * rx2;
            d1 += dx - dy + ry2;
        }
    }

    // Region 2
    const xf: f64 = @floatFromInt(x);
    const yf: f64 = @floatFromInt(y);
    var d2: f64 = (ry2 * (xf + 0.5) * (xf + 0.5)) + (rx2 * (yf - 1.0) * (yf - 1.0)) - (rx2 * ry2);
    while (y >= 0) {
        plotEllipse4(surface, cx64, cy64, x, y, color);
        if (d2 > 0.0) {
            y -= 1;
            dy -= 2.0 * rx2;
            d2 += rx2 - dy;
        } else {
            y -= 1;
            x += 1;
            dx += 2.0 * ry2;
            dy -= 2.0 * rx2;
            d2 += dx - dy + rx2;
        }
    }
}

/// Fill a solid ellipse centered at `(cx, cy)` with radii `(rx, ry)`.
pub fn fillEllipse(surface: *Surface, cx: i32, cy: i32, rx: i32, ry: i32, color: Rgba) void {
    if (rx < 0 or ry < 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;

    const cx64: i64 = cx;
    const cy64: i64 = cy;
    const rx64: i64 = rx;
    const ry64: i64 = ry;

    if (rx64 == 0 and ry64 == 0) {
        blendPixel(surface, cx, cy, color);
        return;
    }
    if (rx64 == 0) {
        fillVSpan(surface, cx64, cy64 - ry64, cy64 + ry64 + 1, color);
        return;
    }
    if (ry64 == 0) {
        fillSpan(surface, cx64 - rx64, cx64 + rx64 + 1, cy64, color);
        return;
    }

    const vis_y0: i64 = @max(cy64 - ry64, 0);
    const vis_y1: i64 = @min(cy64 + ry64, @as(i64, surface.height) - 1);
    if (vis_y0 > vis_y1) return;

    const rx_f: f64 = @floatFromInt(rx64);
    const inv_ry: f64 = 1.0 / @as(f64, @floatFromInt(ry64));

    var py: i64 = vis_y0;
    while (py <= vis_y1) : (py += 1) {
        const norm_y = @as(f64, @floatFromInt(py - cy64)) * inv_ry;
        const rem = 1.0 - norm_y * norm_y;
        if (rem >= 0.0) {
            const dx: i64 = @intFromFloat(@floor(rx_f * @sqrt(rem)));
            fillSpan(surface, cx64 - dx, cx64 + dx + 1, py, color);
        }
    }
}

/// Draw a thick line segment from `(x0, y0)` to `(x1, y1)` with rounded end-caps.
/// Evaluates a clipped capsule distance field so semi-transparent colors blend cleanly
/// without overlapping strokes.
pub fn drawLineThick(surface: *Surface, x0: i32, y0: i32, x1: i32, y1: i32, thickness: i32, color: Rgba) void {
    if (thickness <= 0 or color.a == 0 or surface.width == 0 or surface.height == 0) return;
    if (thickness == 1) {
        surface.drawLine(x0, y0, x1, y1, color);
        return;
    }

    const ax: f64 = @floatFromInt(x0);
    const ay: f64 = @floatFromInt(y0);
    const bx: f64 = @floatFromInt(x1);
    const by: f64 = @floatFromInt(y1);

    const r: f64 = @as(f64, @floatFromInt(thickness)) * 0.5;
    const r_sq: f64 = r * r;
    const pad: i64 = @intFromFloat(@ceil(r));

    const min_x: i64 = @max(@min(@as(i64, x0), @as(i64, x1)) - pad, 0);
    const max_x: i64 = @min(@max(@as(i64, x0), @as(i64, x1)) + pad, @as(i64, surface.width) - 1);
    const min_y: i64 = @max(@min(@as(i64, y0), @as(i64, y1)) - pad, 0);
    const max_y: i64 = @min(@max(@as(i64, y0), @as(i64, y1)) + pad, @as(i64, surface.height) - 1);
    if (min_x > max_x or min_y > max_y) return;

    const abx = bx - ax;
    const aby = by - ay;
    const ab_len_sq = abx * abx + aby * aby;

    var py: i64 = min_y;
    while (py <= max_y) : (py += 1) {
        const fy: f64 = @floatFromInt(py);
        const row_start: usize = @as(usize, @intCast(py)) * @as(usize, surface.width);
        var px: i64 = min_x;
        while (px <= max_x) : (px += 1) {
            const fx: f64 = @floatFromInt(px);
            const apx = fx - ax;
            const apy = fy - ay;
            const t = if (ab_len_sq > 0.0)
                std.math.clamp((apx * abx + apy * aby) / ab_len_sq, 0.0, 1.0)
            else
                0.0;
            const dx = apx - abx * t;
            const dy = apy - aby * t;
            if (dx * dx + dy * dy <= r_sq) {
                const idx = row_start + @as(usize, @intCast(px));
                if (color.a == 255) {
                    surface.pixels[idx] = color;
                } else {
                    surface.pixels[idx] = Rgba.blendOver(color, surface.pixels[idx]);
                }
            }
        }
    }
}

/// Draw a quadratic Bezier curve from `(x0, y0)` through control point `(cx, cy)` to `(x1, y1)`.
pub fn drawQuadraticBezier(
    surface: *Surface,
    x0: f32,
    y0: f32,
    cx: f32,
    cy: f32,
    x1: f32,
    y1: f32,
    color: Rgba,
) void {
    if (color.a == 0 or surface.width == 0 or surface.height == 0) return;
    if (!std.math.isFinite(x0) or !std.math.isFinite(y0) or
        !std.math.isFinite(cx) or !std.math.isFinite(cy) or
        !std.math.isFinite(x1) or !std.math.isFinite(y1))
    {
        return;
    }

    const d0x: f64 = @as(f64, cx) - @as(f64, x0);
    const d0y: f64 = @as(f64, cy) - @as(f64, y0);
    const d1x: f64 = @as(f64, x1) - @as(f64, cx);
    const d1y: f64 = @as(f64, y1) - @as(f64, cy);
    const approx_len = @sqrt(d0x * d0x + d0y * d0y) + @sqrt(d1x * d1x + d1y * d1y);

    const steps_f = std.math.clamp(@ceil(approx_len * 0.5), 4.0, 512.0);
    const steps: usize = @intFromFloat(steps_f);

    var prev_x = clampFloatToI32(@round(x0));
    var prev_y = clampFloatToI32(@round(y0));

    if (approx_len < 1e-4) {
        blendPixel(surface, prev_x, prev_y, color);
        return;
    }

    for (1..steps + 1) |i| {
        const t: f32 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const inv = 1.0 - t;
        const bx = inv * inv * x0 + 2.0 * inv * t * cx + t * t * x1;
        const by = inv * inv * y0 + 2.0 * inv * t * cy + t * t * y1;
        const cur_x = clampFloatToI32(@round(bx));
        const cur_y = clampFloatToI32(@round(by));
        surface.drawLine(prev_x, prev_y, cur_x, cur_y, color);
        prev_x = cur_x;
        prev_y = cur_y;
    }
}

/// Fill an arbitrary simple polygon using scanline rasterization with stack storage
/// (up to `MAX_POLYGON_VERTICES = 64` vertices) and full surface clipping.
pub fn fillPolygon(surface: *Surface, points: []const Point, color: Rgba) void {
    if (points.len < 3 or color.a == 0 or surface.width == 0 or surface.height == 0) return;

    const n = @min(points.len, MAX_POLYGON_VERTICES);

    var min_yf: f32 = std.math.inf(f32);
    var max_yf: f32 = -std.math.inf(f32);
    for (points[0..n]) |pt| {
        if (!std.math.isFinite(pt.x) or !std.math.isFinite(pt.y)) return;
        if (pt.y < min_yf) min_yf = pt.y;
        if (pt.y > max_yf) max_yf = pt.y;
    }

    const sh_f: f32 = @floatFromInt(surface.height);
    if (max_yf < 0.0 or min_yf >= sh_f) return;

    const y_start: usize = @intFromFloat(std.math.clamp(@floor(min_yf), 0.0, sh_f - 1.0));
    const y_end: usize = @intFromFloat(std.math.clamp(@ceil(max_yf), 0.0, sh_f - 1.0));
    if (y_start > y_end) return;

    var xs: [MAX_POLYGON_VERTICES]f32 = undefined;

    for (y_start..y_end + 1) |py| {
        const fy: f32 = @as(f32, @floatFromInt(py)) + 0.5;
        var count: usize = 0;

        var i: usize = 0;
        while (i < n) : (i += 1) {
            const j = if (i + 1 < n) i + 1 else 0;
            const p0 = points[i];
            const p1 = points[j];

            if ((p0.y <= fy and p1.y > fy) or (p1.y <= fy and p0.y > fy)) {
                const t = (fy - p0.y) / (p1.y - p0.y);
                if (count < xs.len) {
                    xs[count] = p0.x + t * (p1.x - p0.x);
                    count += 1;
                }
            }
        }

        if (count < 2) continue;

        // Insertion sort intersections (fast for small N, zero allocations).
        var a: usize = 1;
        while (a < count) : (a += 1) {
            const key = xs[a];
            var b: usize = a;
            while (b > 0 and xs[b - 1] > key) : (b -= 1) {
                xs[b] = xs[b - 1];
            }
            xs[b] = key;
        }

        var k: usize = 0;
        while (k + 1 < count) : (k += 2) {
            const left = xs[k];
            const right = xs[k + 1];
            const x0_f = @ceil(left - 0.5);
            const x1_f = @floor(right - 0.5);
            if (x0_f > x1_f) continue;

            const sw_f: f32 = @floatFromInt(surface.width);
            if (x1_f < 0.0 or x0_f >= sw_f) continue;

            const x0: i64 = @intFromFloat(std.math.clamp(x0_f, 0.0, sw_f));
            const x1_incl: i64 = @intFromFloat(std.math.clamp(x1_f, 0.0, sw_f - 1.0));
            fillSpan(surface, x0, x1_incl + 1, @intCast(py), color);
        }
    }
}

/// Fill an axis-aligned rectangle `(x, y, w, h)` with a linear gradient sampled from `grad`.
/// When `vertical` is true, the gradient runs top-to-bottom; otherwise left-to-right.
pub fn drawGradientRect(
    surface: *Surface,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    grad: Gradient,
    vertical: bool,
) void {
    if (w <= 0 or h <= 0 or surface.width == 0 or surface.height == 0) return;

    const x0_orig: i64 = x;
    const y0_orig: i64 = y;
    const x0: i64 = @max(x0_orig, 0);
    const y0: i64 = @max(y0_orig, 0);
    const x1: i64 = @min(x0_orig + @as(i64, w), @as(i64, surface.width));
    const y1: i64 = @min(y0_orig + @as(i64, h), @as(i64, surface.height));
    if (x0 >= x1 or y0 >= y1) return;

    const ux0: usize = @intCast(x0);
    const ux1: usize = @intCast(x1);
    const uy0: usize = @intCast(y0);
    const uy1: usize = @intCast(y1);
    const stride: usize = surface.width;

    if (vertical) {
        const denom: f32 = if (h > 1) @floatFromInt(h - 1) else 1.0;
        for (uy0..uy1) |py| {
            const t: f32 = if (h <= 1)
                0.0
            else
                @as(f32, @floatFromInt(@as(i64, @intCast(py)) - y0_orig)) / denom;
            const rgb = grad.sample(t);
            const c = Rgba.rgb(rgb.r, rgb.g, rgb.b);
            const row_start = py * stride;
            @memset(surface.pixels[row_start + ux0 .. row_start + ux1], c);
        }
    } else {
        // Compute first visible row, then memcpy to all remaining visible rows.
        const denom: f32 = if (w > 1) @floatFromInt(w - 1) else 1.0;
        const first_row = uy0 * stride;
        for (ux0..ux1) |px| {
            const t: f32 = if (w <= 1)
                0.0
            else
                @as(f32, @floatFromInt(@as(i64, @intCast(px)) - x0_orig)) / denom;
            const rgb = grad.sample(t);
            surface.pixels[first_row + px] = Rgba.rgb(rgb.r, rgb.g, rgb.b);
        }
        const src_slice = surface.pixels[first_row + ux0 .. first_row + ux1];
        for (uy0 + 1..uy1) |py| {
            const row_start = py * stride;
            @memcpy(surface.pixels[row_start + ux0 .. row_start + ux1], src_slice);
        }
    }
}

fn clampFloatToI32(v: f32) i32 {
    if (!std.math.isFinite(v)) return 0;
    const min_f: f32 = @floatFromInt(std.math.minInt(i32));
    const max_f: f32 = 2147483520.0; // Largest exact f32 <= maxInt(i32)
    if (v <= min_f) return std.math.minInt(i32);
    if (v >= max_f) return std.math.maxInt(i32);
    return @intFromFloat(v);
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

test "blendPixel fast paths, SrcOver blending, and bounds safety" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(4, 4);
    surf.clear(Rgba.black);

    // Out-of-bounds must be a no-op
    blendPixel(&surf, -1, 0, Rgba.white);
    blendPixel(&surf, 0, -1, Rgba.white);
    blendPixel(&surf, 4, 0, Rgba.white);
    blendPixel(&surf, 0, 4, Rgba.white);
    try std.testing.expectEqual(Rgba.black, surf.getPixel(0, 0));

    // a == 0 fast path leaves destination unchanged
    blendPixel(&surf, 1, 1, Rgba.rgba(255, 0, 0, 0));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(1, 1));

    // a == 255 fast path overwrites directly
    const blue = Rgba.rgb(0, 0, 255);
    blendPixel(&surf, 1, 1, blue);
    try std.testing.expectEqual(blue, surf.getPixel(1, 1));

    // Semi-transparent red over opaque black -> ~128 red
    blendPixel(&surf, 2, 2, Rgba.rgba(255, 0, 0, 128));
    const blended = surf.getPixel(2, 2);
    try std.testing.expectEqual(@as(u8, 128), blended.r);
    try std.testing.expectEqual(@as(u8, 0), blended.g);
    try std.testing.expectEqual(@as(u8, 0), blended.b);
    try std.testing.expectEqual(@as(u8, 255), blended.a);
}

test "drawRect, fillRect, and fillRoundedRect" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(12, 12);
    surf.clear(Rgba.black);

    const red = Rgba.rgb(255, 0, 0);
    drawRect(&surf, 2, 2, 5, 4, red);
    // Corners and edges drawn, interior untouched
    try std.testing.expectEqual(red, surf.getPixel(2, 2));
    try std.testing.expectEqual(red, surf.getPixel(6, 2));
    try std.testing.expectEqual(red, surf.getPixel(2, 5));
    try std.testing.expectEqual(red, surf.getPixel(6, 5));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(4, 3));

    // Semi-transparent drawRect must NOT double-blend corners
    surf.clear(Rgba.black);
    const half_white = Rgba.rgba(255, 255, 255, 128);
    drawRect(&surf, 1, 1, 4, 4, half_white);
    try std.testing.expectEqual(surf.getPixel(2, 1), surf.getPixel(1, 1));
    try std.testing.expectEqual(surf.getPixel(2, 1), surf.getPixel(4, 4));

    // fillRoundedRect trims corners and fills center
    surf.clear(Rgba.black);
    const green = Rgba.rgb(0, 255, 0);
    fillRoundedRect(&surf, 1, 1, 10, 10, 3, green);
    try std.testing.expectEqual(Rgba.black, surf.getPixel(1, 1));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(10, 1));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(1, 10));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(10, 10));
    try std.testing.expectEqual(green, surf.getPixel(5, 5));
    try std.testing.expectEqual(green, surf.getPixel(5, 1));
    try std.testing.expectEqual(green, surf.getPixel(1, 5));
}

test "drawCircle, fillCircle, drawEllipse, and fillEllipse" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(21, 21);
    surf.clear(Rgba.black);

    const cyan = Rgba.rgb(0, 255, 255);
    drawCircle(&surf, 10, 10, 5, cyan);
    try std.testing.expectEqual(cyan, surf.getPixel(15, 10));
    try std.testing.expectEqual(cyan, surf.getPixel(5, 10));
    try std.testing.expectEqual(cyan, surf.getPixel(10, 15));
    try std.testing.expectEqual(cyan, surf.getPixel(10, 5));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(10, 10));

    // Semi-transparent drawCircle must not double-blend cardinal points
    surf.clear(Rgba.black);
    drawCircle(&surf, 10, 10, 5, Rgba.rgba(255, 0, 0, 128));
    try std.testing.expectEqual(@as(u8, 128), surf.getPixel(15, 10).r);
    try std.testing.expectEqual(@as(u8, 128), surf.getPixel(10, 15).r);

    surf.clear(Rgba.black);
    fillCircle(&surf, 10, 10, 4, cyan);
    try std.testing.expectEqual(cyan, surf.getPixel(10, 10));
    try std.testing.expectEqual(cyan, surf.getPixel(14, 10));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(15, 10));

    surf.clear(Rgba.black);
    const yellow = Rgba.rgb(255, 255, 0);
    drawEllipse(&surf, 10, 10, 8, 4, yellow);
    try std.testing.expectEqual(yellow, surf.getPixel(18, 10));
    try std.testing.expectEqual(yellow, surf.getPixel(2, 10));
    try std.testing.expectEqual(yellow, surf.getPixel(10, 14));
    try std.testing.expectEqual(yellow, surf.getPixel(10, 6));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(10, 10));

    surf.clear(Rgba.black);
    fillEllipse(&surf, 10, 10, 8, 4, yellow);
    try std.testing.expectEqual(yellow, surf.getPixel(10, 10));
    try std.testing.expectEqual(yellow, surf.getPixel(18, 10));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(10, 16));
}

test "drawLineThick, drawQuadraticBezier, fillPolygon, and drawGradientRect" {
    var surf = Surface.init(std.testing.allocator);
    defer surf.deinit();
    try surf.resize(20, 20);
    surf.clear(Rgba.black);

    // Thick horizontal line of thickness 4 at y=10 covers y=8..12
    const magenta = Rgba.rgb(255, 0, 255);
    drawLineThick(&surf, 2, 10, 17, 10, 4, magenta);
    try std.testing.expectEqual(magenta, surf.getPixel(10, 10));
    try std.testing.expectEqual(magenta, surf.getPixel(10, 8));
    try std.testing.expectEqual(magenta, surf.getPixel(10, 12));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(10, 7));

    // Quadratic Bezier hits endpoints and bows toward control point
    surf.clear(Rgba.black);
    const white = Rgba.white;
    drawQuadraticBezier(&surf, 0, 18, 10, 0, 19, 18, white);
    try std.testing.expectEqual(white, surf.getPixel(0, 18));
    try std.testing.expectEqual(white, surf.getPixel(19, 18));
    // Midpoint at t=0.5 is (9.75, 9.0) -> near (10, 9)
    try std.testing.expect(
        surf.getPixel(9, 9).r == 255 or surf.getPixel(10, 9).r == 255,
    );

    // Polygon fill: diamond centered at (10, 10)
    surf.clear(Rgba.black);
    const diamond = [_]Point{
        .{ .x = 10, .y = 2 },
        .{ .x = 18, .y = 10 },
        .{ .x = 10, .y = 18 },
        .{ .x = 2, .y = 10 },
    };
    const orange = Rgba.rgb(255, 128, 0);
    fillPolygon(&surf, &diamond, orange);
    try std.testing.expectEqual(orange, surf.getPixel(10, 10));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(2, 2));
    try std.testing.expectEqual(Rgba.black, surf.getPixel(18, 18));

    // Gradient rect (vertical & horizontal)
    const stops = [_]Rgb{
        Rgb.fromHex(0xFF0000),
        Rgb.fromHex(0x0000FF),
    };
    const grad: Gradient = .{ .stops = &stops };

    surf.clear(Rgba.black);
    drawGradientRect(&surf, 0, 0, 10, 10, grad, true);
    try std.testing.expectEqual(Rgba.rgb(255, 0, 0), surf.getPixel(5, 0));
    try std.testing.expectEqual(Rgba.rgb(0, 0, 255), surf.getPixel(5, 9));

    surf.clear(Rgba.black);
    drawGradientRect(&surf, 0, 0, 10, 10, grad, false);
    try std.testing.expectEqual(Rgba.rgb(255, 0, 0), surf.getPixel(0, 5));
    try std.testing.expectEqual(Rgba.rgb(0, 0, 255), surf.getPixel(9, 5));
}

test "all primitives safe on 0x0..3x3 surfaces and negative/extreme coordinates" {
    const dims = [_][2]u16{
        .{ 0, 0 },
        .{ 1, 1 },
        .{ 2, 2 },
        .{ 3, 3 },
        .{ 0, 5 },
        .{ 5, 0 },
    };

    const stops = [_]Rgb{ Rgb.fromHex(0x112233), Rgb.fromHex(0xAABBCC) };
    const grad: Gradient = .{ .stops = &stops };
    const poly = [_]Point{
        .{ .x = -10, .y = -10 },
        .{ .x = 10, .y = -5 },
        .{ .x = 5, .y = 10 },
        .{ .x = -5, .y = 8 },
    };
    const nan_poly = [_]Point{
        .{ .x = std.math.nan(f32), .y = 0 },
        .{ .x = 1, .y = 1 },
        .{ .x = 0, .y = 2 },
    };

    for (dims) |d| {
        var surf = Surface.init(std.testing.allocator);
        defer surf.deinit();
        try surf.resize(d[0], d[1]);

        const c = Rgba.rgba(200, 100, 50, 180);
        blendPixel(&surf, -5, -5, c);
        blendPixel(&surf, 100, 100, c);
        drawRect(&surf, -3, -3, 10, 10, c);
        drawRect(&surf, 0, 0, -5, 0, c);
        fillRect(&surf, -2, -2, 8, 8, c);
        fillRoundedRect(&surf, -2, -2, 8, 8, 5, c);
        drawCircle(&surf, -1, -1, 4, c);
        drawCircle(&surf, 0, 0, 0, c);
        drawCircle(&surf, 0, 0, -3, c);
        fillCircle(&surf, 1, 1, 5, c);
        drawEllipse(&surf, 0, 0, 5, 2, c);
        drawEllipse(&surf, 0, 0, 0, 3, c);
        drawEllipse(&surf, 0, 0, 3, 0, c);
        fillEllipse(&surf, 1, 1, 4, 2, c);
        drawLineThick(&surf, -50, -50, 50, 50, 3, c);
        drawLineThick(&surf, 0, 0, 2, 2, 1, c);
        drawLineThick(&surf, 0, 0, 2, 2, 0, c);
        drawQuadraticBezier(&surf, -10, 0, 2, -5, 10, 10, c);
        drawQuadraticBezier(&surf, std.math.nan(f32), 0, 1, 1, 2, 2, c);
        fillPolygon(&surf, &poly, c);
        fillPolygon(&surf, &nan_poly, c);
        drawGradientRect(&surf, -2, -2, 8, 8, grad, true);
        drawGradientRect(&surf, -2, -2, 8, 8, grad, false);
    }
}
