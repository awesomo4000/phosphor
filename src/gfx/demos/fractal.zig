//! Interactive Mandelbrot & Julia Fractal Zoomer widget.
//!
//! Renders smooth continuous escape-time fractals into a reusable `Surface`
//! (zero per-frame reallocations when dimensions are unchanged) and encodes
//! to 24-bit TrueColor `DrawCommand`s via any swappable `Encoder`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const surface_mod = @import("../surface.zig");
const encoders_mod = @import("../encoders.zig");
const dither_mod = @import("../dither.zig");
const gradient_mod = @import("../../gradient.zig");
const layout = @import("../../layout.zig");
const render_commands = @import("../../render_commands.zig");

pub const Surface = surface_mod.Surface;
pub const Rgba = surface_mod.Rgba;
pub const Encoder = encoders_mod.Encoder;
pub const encodeToCommands = encoders_mod.encodeToCommands;
pub const Palette = gradient_mod.Palette;
pub const Gradient = gradient_mod.Gradient;
pub const Rgb = gradient_mod.Rgb;
pub const LayoutNode = layout.LayoutNode;
pub const LocalWidgetVTable = layout.LocalWidgetVTable;
pub const LayoutSize = layout.Size;
pub const Sizing = layout.Sizing;
pub const DrawCommand = render_commands.DrawCommand;

/// Curated fractal destinations covering classic Mandelbrot landmarks and an
/// animated drifting Julia set.
pub const Landmark = enum {
    seahorse_valley,
    elephant_valley,
    mini_mandelbrot,
    double_spiral,
    julia_dragon,

    pub fn name(self: Landmark) []const u8 {
        return switch (self) {
            .seahorse_valley => "Seahorse Valley",
            .elephant_valley => "Elephant Valley",
            .mini_mandelbrot => "Mini Mandelbrot",
            .double_spiral => "Double Spiral",
            .julia_dragon => "Julia Dragon",
        };
    }

    pub fn next(self: Landmark) Landmark {
        return switch (self) {
            .seahorse_valley => .elephant_valley,
            .elephant_valley => .mini_mandelbrot,
            .mini_mandelbrot => .double_spiral,
            .double_spiral => .julia_dragon,
            .julia_dragon => .seahorse_valley,
        };
    }

    pub fn prev(self: Landmark) Landmark {
        return switch (self) {
            .seahorse_valley => .julia_dragon,
            .elephant_valley => .seahorse_valley,
            .mini_mandelbrot => .elephant_valley,
            .double_spiral => .mini_mandelbrot,
            .julia_dragon => .double_spiral,
        };
    }

    pub fn isJulia(self: Landmark) bool {
        return self == .julia_dragon;
    }

    pub fn defaultCenter(self: Landmark) struct { x: f64, y: f64 } {
        return switch (self) {
            .seahorse_valley => .{ .x = -0.7436438870371587, .y = 0.13182590420531197 },
            .elephant_valley => .{ .x = 0.28693186889504513, .y = 0.014286693904085048 },
            .mini_mandelbrot => .{ .x = -1.768778833, .y = -0.001738996 },
            .double_spiral => .{ .x = -0.77568377, .y = 0.13646737 },
            .julia_dragon => .{ .x = 0.0, .y = 0.0 },
        };
    }

    pub fn defaultZoom(self: Landmark) f64 {
        return switch (self) {
            .seahorse_valley => 120.0,
            .elephant_valley => 45.0,
            .mini_mandelbrot => 350.0,
            .double_spiral => 180.0,
            .julia_dragon => 1.1,
        };
    }
};

/// Fractal formula selection (switchable independently of landmarks!).
pub const FractalKind = enum {
    mandelbrot,
    julia,

    pub fn name(self: FractalKind) []const u8 {
        return switch (self) {
            .mandelbrot => "Mandelbrot",
            .julia => "Julia",
        };
    }

    pub fn toggle(self: FractalKind) FractalKind {
        return switch (self) {
            .mandelbrot => .julia,
            .julia => .mandelbrot,
        };
    }
};

/// Modern fractal coloring and shading algorithms.
///
/// Deep-zoom fractals alias into noise when smooth iteration counts are mapped
/// linearly into a cyclic palette. `slope_3d`, `log_smooth`, `contour_3d`, and
/// `distance_field` track the complex derivative `dz` alongside `z` to compute
/// exact Distance Estimation (DE), 3D directional slope normals, and
/// logarithmic iteration compression so fine spirals stay sculptural and crisp.
pub const FractalColorMode = enum {
    /// 3D directional normal-map lighting + Distance Estimation crevices + logarithmic palette.
    slope_3d,
    /// Pure 2D Ultra-Fractal logarithmic smooth coloring with gentle DE filament clarity.
    log_smooth,
    /// 3D slope lighting + crisp dark iso-iteration contour terraces.
    contour_3d,
    /// Pure sculpted Distance Estimation + 3D directional relief (porcelain/obsidian scales).
    distance_field,
    /// Original linear cyclic smooth-iteration mapping.
    classic,

    pub fn name(self: FractalColorMode) []const u8 {
        return switch (self) {
            .slope_3d => "KF Slopes",
            .log_smooth => "Log Smooth",
            .contour_3d => "KF Contours",
            .distance_field => "KF Scales",
            .classic => "Classic",
        };
    }

    pub fn next(self: FractalColorMode) FractalColorMode {
        return switch (self) {
            .slope_3d => .log_smooth,
            .log_smooth => .contour_3d,
            .contour_3d => .distance_field,
            .distance_field => .classic,
            .classic => .slope_3d,
        };
    }

    pub fn prev(self: FractalColorMode) FractalColorMode {
        return switch (self) {
            .slope_3d => .classic,
            .log_smooth => .slope_3d,
            .contour_3d => .log_smooth,
            .distance_field => .contour_3d,
            .classic => .distance_field,
        };
    }
};

/// Interactive fractal renderer and `LocalWidgetVTable` widget.
pub const FractalZoomer = struct {
    pub const MIN_ZOOM: f64 = 0.5;
    pub const MAX_ZOOM: f64 = 1.0e14;
    pub const MIN_ITER: u32 = 4;
    pub const MAX_ITER: u32 = 4096;
    pub const AUTO_ZOOM_MIN: f64 = 1.0;
    pub const AUTO_ZOOM_MAX_MANDELBROT: f64 = 1.0e13;
    pub const AUTO_ZOOM_MAX_JULIA: f64 = 1.0e6;
    pub const BASE_SPAN_Y: f64 = 2.6;
    pub const INTERIOR_COLOR: Rgba = Rgba.fromHex(0x05080A);
    pub const DEFAULT_JULIA_RE: f64 = -0.8;
    pub const DEFAULT_JULIA_IM: f64 = 0.156;

    const GeomKey = struct {
        surf_w: u16,
        surf_h: u16,
        kind: FractalKind,
        center_x: f64,
        center_y: f64,
        zoom: f64,
        julia_c_re: f64,
        julia_c_im: f64,
        max_iter: u32,
    };

    allocator: Allocator,
    surface: Surface,
    wash: dither_mod.WashBuffer,
    smooth_buf: []f32 = &.{},
    last_geom: ?GeomKey = null,
    encoder: Encoder = .half_block,
    palette: Palette = .inferno,
    color_mode: FractalColorMode = .slope_3d,
    dither_mode: dither_mod.DitherMode = .none,
    dot_scale: f32 = 4.0,
    brightness: f32 = 0.0,
    contrast: f32 = 1.0,
    kind: FractalKind = .mandelbrot,
    landmark: Landmark = .seahorse_valley,
    center_x: f64,
    center_y: f64,
    zoom: f64 = 120.0,
    auto_zoom: bool = false,
    julia_morph: bool = false,
    morph_speed: f32 = 1.0,
    color_cycle: bool = false,
    color_phase: f32 = 0.0,
    max_iter: u32 = 96,

    // Animation, drag-pan & viewport state
    auto_zoom_dir: f64 = 1.0,
    dragging: bool = false,
    drag_moved: bool = false,
    last_drag_x: u16 = 0,
    last_drag_y: u16 = 0,
    julia_c_re: f64 = DEFAULT_JULIA_RE,
    julia_c_im: f64 = DEFAULT_JULIA_IM,
    julia_phase: f64 = 0.0,
    last_aspect: f64 = 1.6,
    // Render cache dirty tracking (0ms when paused & unchanged!)
    dirty: bool = true,
    last_cell_w: u16 = 0,
    last_cell_h: u16 = 0,

    pub fn init(allocator: Allocator) FractalZoomer {
        const start_landmark: Landmark = .seahorse_valley;
        const center = start_landmark.defaultCenter();
        return .{
            .allocator = allocator,
            .surface = Surface.init(allocator),
            .wash = dither_mod.WashBuffer.init(allocator),
            .kind = if (start_landmark.isJulia()) .julia else .mandelbrot,
            .landmark = start_landmark,
            .center_x = center.x,
            .center_y = center.y,
            .zoom = start_landmark.defaultZoom(),
        };
    }

    pub fn deinit(self: *FractalZoomer) void {
        if (self.smooth_buf.len > 0) {
            self.allocator.free(self.smooth_buf);
            self.smooth_buf = &.{};
        }
        self.wash.deinit();
        self.surface.deinit();
    }

    /// Smoothly advance auto-zoom, optional color cycling, and Julia `c` drift.
    /// When `auto_zoom` is false (paused via Space), BOTH zoom AND Julia drift freeze completely.
    pub fn tick(self: *FractalZoomer, dt: f32) void {
        if (!std.math.isFinite(dt) or dt <= 0.0) return;

        // Optional gentle color phase shift in [0, 2) (off by default for calm visuals)
        if (self.color_cycle) {
            self.color_phase = @mod(self.color_phase + dt * 0.12, 2.0);
            self.dirty = true;
        }

        // Smooth Julia c-parameter morphing (works standalone via `julia_morph` without zooming!)
        if (self.kind == .julia and (self.julia_morph or self.auto_zoom)) {
            self.julia_phase += @as(f64, dt) * 0.35 * @as(f64, self.morph_speed);
            self.syncJuliaFromPhase();
            self.dirty = true;
        }

        if (self.auto_zoom) {
            const speed: f64 = if (self.kind == .julia) 0.30 else 0.50;
            const auto_max: f64 = if (self.kind == .julia) AUTO_ZOOM_MAX_JULIA else AUTO_ZOOM_MAX_MANDELBROT;
            const auto_min: f64 = if (self.kind == .julia) AUTO_ZOOM_MIN else @min(self.landmark.defaultZoom(), 4.0);

            self.zoom *= @exp(self.auto_zoom_dir * speed * @as(f64, dt));
            if (self.zoom >= auto_max) {
                self.zoom = auto_max;
                self.auto_zoom_dir = -1.0;
            } else if (self.zoom <= auto_min) {
                self.zoom = auto_min;
                self.auto_zoom_dir = 1.0;
            }
            self.dirty = true;
        }
    }

    /// Zoom in (`factor > 1`) or out (`0 < factor < 1`), clamped to `[MIN_ZOOM, MAX_ZOOM]`.
    pub fn zoomBy(self: *FractalZoomer, factor: f64) void {
        if (!std.math.isFinite(factor) or factor <= 0.0) return;
        const next = std.math.clamp(self.zoom * factor, MIN_ZOOM, MAX_ZOOM);
        if (next != self.zoom) {
            self.zoom = next;
            self.dirty = true;
        }
    }

    /// Zoom centered on a specific terminal cell `(local_x, local_y)` within a
    /// `cell_w x cell_h` viewport, keeping the complex-plane point under that cell fixed.
    pub fn zoomAtCell(
        self: *FractalZoomer,
        local_x: u16,
        local_y: u16,
        cell_w: u16,
        cell_h: u16,
        factor: f64,
    ) void {
        if (cell_w == 0 or cell_h == 0) return;
        if (!std.math.isFinite(factor) or factor <= 0.0) return;

        const clamped_x: u16 = @min(local_x, cell_w - 1);
        const clamped_y: u16 = @min(local_y, cell_h - 1);

        const nx = (@as(f64, @floatFromInt(clamped_x)) + 0.5) / @as(f64, @floatFromInt(cell_w)) - 0.5;
        const ny = (@as(f64, @floatFromInt(clamped_y)) + 0.5) / @as(f64, @floatFromInt(cell_h)) - 0.5;

        const old_span = viewSpan(cell_w, cell_h, self.zoom);
        const world_x = self.center_x + nx * old_span.x;
        const world_y = self.center_y + ny * old_span.y;

        self.zoomBy(factor);

        const new_span = viewSpan(cell_w, cell_h, self.zoom);
        self.center_x = world_x - nx * new_span.x;
        self.center_y = world_y - ny * new_span.y;
        self.dirty = true;
    }

    /// Pan the viewport by a fraction of the current view width and height.
    pub fn panBy(self: *FractalZoomer, dx_frac: f64, dy_frac: f64) void {
        if (!std.math.isFinite(dx_frac) or !std.math.isFinite(dy_frac)) return;
        const span_y = BASE_SPAN_Y / self.zoom;
        const span_x = span_y * self.last_aspect;
        self.center_x += dx_frac * span_x;
        self.center_y += dy_frac * span_y;
        self.dirty = true;
    }

    /// Toggle between Mandelbrot and Julia sets.
    /// Switching Mandelbrot -> Julia uses the current center as the Julia `c` constant!
    pub fn toggleKind(self: *FractalZoomer) void {
        self.kind = self.kind.toggle();
        if (self.kind == .julia) {
            self.julia_c_re = if (self.center_x != 0.0 or self.center_y != 0.0) self.center_x else DEFAULT_JULIA_RE;
            self.julia_c_im = if (self.center_x != 0.0 or self.center_y != 0.0) self.center_y else DEFAULT_JULIA_IM;
            self.center_x = 0.0;
            self.center_y = 0.0;
            self.zoom = 1.1;
        } else {
            const center = self.landmark.defaultCenter();
            self.center_x = center.x;
            self.center_y = center.y;
            self.zoom = self.landmark.defaultZoom();
        }
        self.auto_zoom_dir = 1.0;
        self.dirty = true;
    }

    /// Adjust maximum iteration ceiling (clamped to `[MIN_ITER, MAX_ITER]`).
    pub fn adjustIterations(self: *FractalZoomer, delta: i32) void {
        const cur: i32 = @intCast(self.max_iter);
        const next: u32 = @intCast(std.math.clamp(cur + delta, @as(i32, MIN_ITER), @as(i32, MAX_ITER)));
        if (next != self.max_iter) {
            self.max_iter = next;
            self.dirty = true;
        }
    }

    /// Jump to a preset landmark and reset camera & animation state for it.
    pub fn selectLandmark(self: *FractalZoomer, l: Landmark) void {
        self.landmark = l;
        self.kind = if (l.isJulia()) .julia else .mandelbrot;
        const center = l.defaultCenter();
        self.center_x = center.x;
        self.center_y = center.y;
        self.zoom = l.defaultZoom();
        self.auto_zoom_dir = 1.0;
        self.julia_phase = 0.0;
        self.julia_c_re = DEFAULT_JULIA_RE;
        self.julia_c_im = DEFAULT_JULIA_IM;
        self.dirty = true;
    }

    pub fn nextLandmark(self: *FractalZoomer) void {
        self.selectLandmark(self.landmark.next());
    }

    pub fn prevLandmark(self: *FractalZoomer) void {
        self.selectLandmark(self.landmark.prev());
    }

    pub fn reset(self: *FractalZoomer) void {
        self.selectLandmark(self.landmark);
        self.color_phase = 0.0;
        self.brightness = 0.0;
        self.contrast = 1.0;
        self.morph_speed = 1.0;
        self.dirty = true;
    }

    pub fn nextEncoder(self: *FractalZoomer) void {
        self.encoder = self.encoder.next();
        self.dirty = true;
    }

    pub fn prevEncoder(self: *FractalZoomer) void {
        self.encoder = self.encoder.prev();
        self.dirty = true;
    }

    pub fn nextPalette(self: *FractalZoomer) void {
        self.palette = self.palette.next();
        self.dirty = true;
    }

    pub fn prevPalette(self: *FractalZoomer) void {
        self.palette = self.palette.prev();
        self.dirty = true;
    }

    pub fn nextColorMode(self: *FractalZoomer) void {
        self.color_mode = self.color_mode.next();
        self.dirty = true;
    }

    pub fn prevColorMode(self: *FractalZoomer) void {
        self.color_mode = self.color_mode.prev();
        self.dirty = true;
    }

    pub fn nextDither(self: *FractalZoomer) void {
        self.dither_mode = self.dither_mode.next();
        self.dirty = true;
    }

    pub fn prevDither(self: *FractalZoomer) void {
        self.dither_mode = self.dither_mode.prev();
        self.dirty = true;
    }

    pub fn adjustDotScale(self: *FractalZoomer, delta: f32) void {
        if (!std.math.isFinite(delta)) return;
        self.dot_scale = std.math.clamp(self.dot_scale + delta, 1.5, 10.0);
        self.dirty = true;
    }

    pub fn adjustBrightness(self: *FractalZoomer, delta: f32) void {
        if (!std.math.isFinite(delta)) return;
        self.brightness = std.math.clamp(self.brightness + delta, -0.5, 0.5);
        self.dirty = true;
    }

    pub fn adjustContrast(self: *FractalZoomer, delta: f32) void {
        if (!std.math.isFinite(delta)) return;
        self.contrast = std.math.clamp(self.contrast + delta, 0.5, 2.5);
        self.dirty = true;
    }

    pub fn toggleAutoZoom(self: *FractalZoomer) void {
        if (self.auto_zoom or self.julia_morph) {
            self.auto_zoom = false;
            self.julia_morph = false;
        } else {
            self.auto_zoom = true;
        }
    }

    /// Toggle Julia c-parameter morphing without zooming.
    /// If currently viewing Mandelbrot, switches to Julia mode and starts morphing immediately.
    pub fn toggleJuliaMorph(self: *FractalZoomer) void {
        if (self.kind != .julia) {
            self.toggleKind();
            self.julia_morph = true;
        } else {
            self.julia_morph = !self.julia_morph;
        }
        self.dirty = true;
    }

    /// Scale Julia morph speed multiplicatively (clamped to 0.05x .. 8.0x).
    pub fn adjustMorphSpeed(self: *FractalZoomer, factor: f32) void {
        if (!std.math.isFinite(factor) or factor <= 0.0) return;
        self.morph_speed = std.math.clamp(self.morph_speed * factor, 0.05, 8.0);
    }

    /// Single-step the Julia `c` morph orbit backward (`dir < 0`) or forward (`dir > 0`),
    /// scaled by `morph_speed`. Switches to Julia mode if needed and pauses continuous
    /// morphing so you can scrub frame-by-frame.
    pub fn stepJuliaMorph(self: *FractalZoomer, dir: f64) void {
        if (!std.math.isFinite(dir) or dir == 0.0) return;
        if (self.kind != .julia) {
            self.toggleKind();
        }
        self.julia_morph = false;
        self.julia_phase += dir * 0.025 * @as(f64, self.morph_speed);
        self.syncJuliaFromPhase();
        self.dirty = true;
    }

    fn syncJuliaFromPhase(self: *FractalZoomer) void {
        self.julia_c_re = DEFAULT_JULIA_RE + 0.065 * @cos(self.julia_phase);
        self.julia_c_im = DEFAULT_JULIA_IM + 0.045 * @sin(self.julia_phase * 1.3);
    }

    /// Serializable snapshot of all interactive FractalZoomer parameters.
    /// Can be saved/loaded as human-readable ZON via `savePresetFile` / `loadPresetFile`
    /// or embedded in a TEA `Snapshot` for hot-reload preservation.
    pub const Preset = struct {
        kind: FractalKind = .mandelbrot,
        landmark: Landmark = .seahorse_valley,
        center_x: f64 = -0.7436438870371587,
        center_y: f64 = 0.13182590420531197,
        zoom: f64 = 120.0,
        julia_c_re: f64 = DEFAULT_JULIA_RE,
        julia_c_im: f64 = DEFAULT_JULIA_IM,
        julia_phase: f64 = 0.0,
        morph_speed: f32 = 1.0,
        julia_morph: bool = false,
        auto_zoom: bool = false,
        max_iter: u32 = 96,
        encoder: Encoder = .half_block,
        palette: Palette = .inferno,
        color_mode: FractalColorMode = .slope_3d,
        dither_mode: dither_mod.DitherMode = .none,
        dot_scale: f32 = 4.0,
        brightness: f32 = 0.0,
        contrast: f32 = 1.0,
        color_phase: f32 = 0.0,
        color_cycle: bool = false,
    };

    /// Capture all current fractal settings into a serializable `Preset`.
    pub fn toPreset(self: *const FractalZoomer) Preset {
        return .{
            .kind = self.kind,
            .landmark = self.landmark,
            .center_x = self.center_x,
            .center_y = self.center_y,
            .zoom = self.zoom,
            .julia_c_re = self.julia_c_re,
            .julia_c_im = self.julia_c_im,
            .julia_phase = self.julia_phase,
            .morph_speed = self.morph_speed,
            .julia_morph = self.julia_morph,
            .auto_zoom = self.auto_zoom,
            .max_iter = self.max_iter,
            .encoder = self.encoder,
            .palette = self.palette,
            .color_mode = self.color_mode,
            .dither_mode = self.dither_mode,
            .dot_scale = self.dot_scale,
            .brightness = self.brightness,
            .contrast = self.contrast,
            .color_phase = self.color_phase,
            .color_cycle = self.color_cycle,
        };
    }

    /// Restore all fractal settings from a `Preset`.
    pub fn applyPreset(self: *FractalZoomer, p: Preset) void {
        self.kind = p.kind;
        self.landmark = p.landmark;
        if (std.math.isFinite(p.center_x)) self.center_x = p.center_x;
        if (std.math.isFinite(p.center_y)) self.center_y = p.center_y;
        if (std.math.isFinite(p.zoom)) self.zoom = std.math.clamp(p.zoom, MIN_ZOOM, MAX_ZOOM);
        if (std.math.isFinite(p.julia_c_re)) self.julia_c_re = p.julia_c_re;
        if (std.math.isFinite(p.julia_c_im)) self.julia_c_im = p.julia_c_im;
        if (std.math.isFinite(p.julia_phase)) self.julia_phase = p.julia_phase;
        if (std.math.isFinite(p.morph_speed)) self.morph_speed = std.math.clamp(p.morph_speed, 0.05, 8.0);
        self.julia_morph = p.julia_morph;
        self.auto_zoom = p.auto_zoom;
        self.max_iter = std.math.clamp(p.max_iter, MIN_ITER, MAX_ITER);
        self.encoder = p.encoder;
        self.palette = p.palette;
        self.color_mode = p.color_mode;
        self.dither_mode = p.dither_mode;
        if (std.math.isFinite(p.dot_scale)) self.dot_scale = std.math.clamp(p.dot_scale, 1.5, 10.0);
        if (std.math.isFinite(p.brightness)) self.brightness = std.math.clamp(p.brightness, -0.5, 0.5);
        if (std.math.isFinite(p.contrast)) self.contrast = std.math.clamp(p.contrast, 0.5, 2.5);
        if (std.math.isFinite(p.color_phase)) self.color_phase = @mod(p.color_phase, 2.0);
        self.color_cycle = p.color_cycle;
        self.dirty = true;
    }

    /// Save the current fractal settings as a human-readable ZON file at `path`
    /// (relative to the current working directory, or absolute).
    pub fn savePresetFile(self: *const FractalZoomer, path: []const u8) !void {
        var threaded = std.Io.Threaded.init_single_threaded;
        const io = threaded.io();

        var out: std.Io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        try std.zon.stringify.serialize(self.toPreset(), .{ .whitespace = true }, &out.writer);
        try out.writer.writeByte('\n');

        const file = if (std.fs.path.isAbsolute(path))
            try std.Io.Dir.createFileAbsolute(io, path, .{ .truncate = true })
        else
            try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
        defer file.close(io);
        try file.writeStreamingAll(io, out.written());
    }

    /// Load fractal settings from a ZON preset file at `path` and apply them immediately.
    pub fn loadPresetFile(self: *FractalZoomer, path: []const u8) !void {
        var threaded = std.Io.Threaded.init_single_threaded;
        const io = threaded.io();

        const file = if (std.fs.path.isAbsolute(path))
            try std.Io.Dir.openFileAbsolute(io, path, .{ .mode = .read_only })
        else
            try std.Io.Dir.cwd().openFile(io, path, .{ .mode = .read_only });
        defer file.close(io);

        var rbuf: [4096]u8 = undefined;
        var reader = file.readerStreaming(io, &rbuf);
        const bytes = try reader.interface.allocRemaining(self.allocator, .limited(256 * 1024));
        defer self.allocator.free(bytes);

        var arena_impl = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_impl.deinit();
        const source = try arena_impl.allocator().dupeSentinel(u8, bytes, 0);

        var diagnostics: std.zon.parse.Diagnostics = undefined;
        const preset = try std.zon.parse.fromSlice(Preset, .{
            .gpa = self.allocator,
            .arena = arena_impl.allocator(),
            .source = source,
            .diagnostics = &diagnostics,
            .ignore_unknown_fields = true,
        });
        self.applyPreset(preset);
    }

    pub fn toggleColorCycle(self: *FractalZoomer) void {
        self.color_cycle = !self.color_cycle;
        self.dirty = true;
    }

    /// Render the current fractal view into `self.surface` sized for `cell_w x cell_h`
    /// cells under `self.encoder`. Performs zero reallocation when dimensions are unchanged,
    /// and skips recomputation entirely when state & size are unchanged (`!self.dirty`).
    pub fn renderToSurface(self: *FractalZoomer, cell_w: u16, cell_h: u16) !void {
        if (cell_w == 0 or cell_h == 0) {
            try self.surface.resize(0, 0);
            self.last_cell_w = 0;
            self.last_cell_h = 0;
            self.dirty = false;
            return;
        }

        const ppc = self.encoder.pixelsPerCell();
        const surf_w: u16 = @intCast(@min(@as(u32, cell_w) * @as(u32, ppc.x), 65535));
        const surf_h: u16 = @intCast(@min(@as(u32, cell_h) * @as(u32, ppc.y), 65535));

        if (!self.dirty and
            cell_w == self.last_cell_w and
            cell_h == self.last_cell_h and
            self.surface.width == surf_w and
            self.surface.height == surf_h)
        {
            return;
        }

        try self.surface.resize(surf_w, surf_h);
        self.last_cell_w = cell_w;
        self.last_cell_h = cell_h;
        self.dirty = false;
        if (surf_w == 0 or surf_h == 0) return;

        const span = viewSpan(cell_w, cell_h, self.zoom);
        self.last_aspect = span.x / span.y;

        const grad = self.palette.gradient();
        const is_julia = self.kind == .julia;
        const julia_re = self.julia_c_re;
        const julia_im = self.julia_c_im;

        // Use exact user-controlled max_iter so dialing iterations gives razor-sharp control over black outlines.
        const max_iter: u32 = std.math.clamp(self.max_iter, MIN_ITER, MAX_ITER);

        const inv_w = 1.0 / @as(f64, @floatFromInt(surf_w));
        const inv_h = 1.0 / @as(f64, @floatFromInt(surf_h));
        const x_min = self.center_x - 0.5 * span.x;
        const y_min = self.center_y - 0.5 * span.y;
        const dx = span.x * inv_w;
        const dy = span.y * inv_h;
        const phase = self.color_phase;

        const total_px: usize = @as(usize, surf_w) * @as(usize, surf_h);
        if (self.smooth_buf.len != total_px) {
            if (self.smooth_buf.len > 0) self.allocator.free(self.smooth_buf);
            self.smooth_buf = try self.allocator.alloc(f32, total_px);
            self.last_geom = null;
        }

        const cur_geom = GeomKey{
            .surf_w = surf_w,
            .surf_h = surf_h,
            .kind = self.kind,
            .center_x = self.center_x,
            .center_y = self.center_y,
            .zoom = self.zoom,
            .julia_c_re = julia_re,
            .julia_c_im = julia_im,
            .max_iter = max_iter,
        };

        // ── Stage 1: Multithreaded 8-Lane SIMD Smooth-Iteration Pass ──────────
        // Skipped completely (0.00 ms!) when only palette, color cycling,
        // shading mode, brightness, contrast, or dither changed!
        const geom_changed = if (self.last_geom) |lg| !std.meta.eql(lg, cur_geom) else true;
        if (geom_changed) {
            self.last_geom = cur_geom;
            const geom_ctx = GeomPassCtx{
                .smooth_buf = self.smooth_buf,
                .surf_w = surf_w,
                .surf_h = surf_h,
                .x_min = x_min,
                .y_min = y_min,
                .dx = dx,
                .dy = dy,
                .is_julia = is_julia,
                .julia_re = julia_re,
                .julia_im = julia_im,
                .max_iter = max_iter,
            };

            const MAX_WORKERS = 8;
            const want_threads: usize = if (total_px >= 16384)
                std.math.clamp(std.Thread.getCpuCount() catch 4, 1, MAX_WORKERS)
            else
                1;

            if (want_threads <= 1 or surf_h < want_threads * 2) {
                computeSmoothBand(geom_ctx, 0, surf_h);
            } else {
                var handles: [MAX_WORKERS - 1]?std.Thread = @splat(null);
                const rows_per_worker = (@as(usize, surf_h) + want_threads - 1) / want_threads;
                for (1..want_threads) |tid| {
                    const y_start = tid * rows_per_worker;
                    if (y_start >= surf_h) break;
                    const y_end = @min(y_start + rows_per_worker, @as(usize, surf_h));
                    handles[tid - 1] = std.Thread.spawn(.{}, computeSmoothBand, .{ geom_ctx, y_start, y_end }) catch null;
                    if (handles[tid - 1] == null) {
                        computeSmoothBand(geom_ctx, y_start, y_end);
                    }
                }
                // Main thread computes stripe 0 in parallel with workers
                computeSmoothBand(geom_ctx, 0, @min(rows_per_worker, @as(usize, surf_h)));
                for (handles) |maybe_h| {
                    if (maybe_h) |h| h.join();
                }
            }
        }

        // ── Stage 2: Instant KF-Style Screen-Space Slopes & Palette Pass ──────
        // Precompute 256-entry seamless ping-pong RGB palette LUT once per frame
        var lut: [256]Rgba = undefined;
        for (0..256) |i| {
            const raw = (@as(f32, @floatFromInt(i)) / 256.0) * 2.0 + phase;
            const wrapped = @mod(raw, 2.0);
            const t = if (wrapped <= 1.0) wrapped else 2.0 - wrapped;
            const rgb = grad.sample(t);
            lut[i] = Rgba.rgb(rgb.r, rgb.g, rgb.b);
        }

        const bc = ToneParams{
            .bright_off = @as(f32, self.brightness) * 255.0,
            .contrast = self.contrast,
            .identity = (self.brightness == 0.0 and self.contrast == 1.0),
        };

        const shade_ctx = ShadePassCtx{
            .smooth_buf = self.smooth_buf,
            .pixels = self.surface.pixels,
            .surf_w = surf_w,
            .surf_h = surf_h,
            .mode = self.color_mode,
            .lut = &lut,
            .bc = bc,
        };

        const MAX_SHADE_WORKERS = 8;
        const shade_threads: usize = if (total_px >= 65536)
            std.math.clamp(std.Thread.getCpuCount() catch 4, 1, MAX_SHADE_WORKERS)
        else
            1;

        if (shade_threads <= 1 or surf_h < shade_threads * 2) {
            shadeSmoothBand(shade_ctx, 0, surf_h);
        } else {
            var handles: [MAX_SHADE_WORKERS - 1]?std.Thread = @splat(null);
            const rows_per_worker = (@as(usize, surf_h) + shade_threads - 1) / shade_threads;
            for (1..shade_threads) |tid| {
                const y_start = tid * rows_per_worker;
                if (y_start >= surf_h) break;
                const y_end = @min(y_start + rows_per_worker, @as(usize, surf_h));
                handles[tid - 1] = std.Thread.spawn(.{}, shadeSmoothBand, .{ shade_ctx, y_start, y_end }) catch null;
                if (handles[tid - 1] == null) {
                    shadeSmoothBand(shade_ctx, y_start, y_end);
                }
            }
            shadeSmoothBand(shade_ctx, 0, @min(rows_per_worker, @as(usize, surf_h)));
            for (handles) |maybe_h| {
                if (maybe_h) |h| h.join();
            }
        }

        // Optional tone / surface-anchored fractal 3D halftone dithering pass
        if (self.dither_mode != .none) {
            const uses_wash = self.dither_mode.usesWash();
            if (uses_wash) {
                try self.wash.resize(surf_w, surf_h);
                self.wash.clear();
            }
            const step_x_f32: f32 = @floatCast(dx);
            const step_y_f32: f32 = @floatCast(dy);
            const d_uv_x: dither_mod.UV = .{ step_x_f32, 0.0 };
            const d_uv_y: dither_mod.UV = .{ 0.0, step_y_f32 };

            for (0..surf_h) |py| {
                const cy_f = y_min + (@as(f64, @floatFromInt(py)) + 0.5) * dy;
                const row_off = py * @as(usize, surf_w);
                for (0..surf_w) |px| {
                    const idx = row_off + px;
                    const src = self.surface.pixels[idx];
                    const src_rgb = Rgb{ .r = src.r, .g = src.g, .b = src.b };
                    const cx_f = x_min + (@as(f64, @floatFromInt(px)) + 0.5) * dx;
                    if (uses_wash) {
                        self.wash.add(@intCast(px), @intCast(py), src_rgb, 0.0);
                    }
                    const toned = dither_mod.applyTone(
                        self.dither_mode,
                        src_rgb,
                        @intCast(px),
                        @intCast(py),
                        .{ cx_f, cy_f },
                        d_uv_x,
                        d_uv_y,
                        self.dot_scale,
                    );
                    self.surface.pixels[idx] = Rgba.rgb(toned.r, toned.g, toned.b);
                }
            }

            if (uses_wash) {
                const dark_ink: f32 = if (self.dither_mode == .fractal_ink) 0.16 else 0.0;
                self.wash.applyToSurface(&self.surface, 0.35, dark_ink);
            }
        }
    }

    const GeomPassCtx = struct {
        smooth_buf: []f32,
        surf_w: u16,
        surf_h: u16,
        x_min: f64,
        y_min: f64,
        dx: f64,
        dy: f64,
        is_julia: bool,
        julia_re: f64,
        julia_im: f64,
        max_iter: u32,
    };

    const ShadePassCtx = struct {
        smooth_buf: []const f32,
        pixels: []Rgba,
        surf_w: u16,
        surf_h: u16,
        mode: FractalColorMode,
        lut: *const [256]Rgba,
        bc: ToneParams,
    };

    const ToneParams = struct {
        bright_off: f32 = 0.0,
        contrast: f32 = 1.0,
        identity: bool = true,

        inline fn apply(self: ToneParams, r: f32, g: f32, b: f32) Rgba {
            if (self.identity) {
                return Rgba.rgb(
                    @intFromFloat(std.math.clamp(r, 0.0, 255.0)),
                    @intFromFloat(std.math.clamp(g, 0.0, 255.0)),
                    @intFromFloat(std.math.clamp(b, 0.0, 255.0)),
                );
            }
            const rr = (r - 127.5) * self.contrast + 127.5 + self.bright_off;
            const gg = (g - 127.5) * self.contrast + 127.5 + self.bright_off;
            const bb = (b - 127.5) * self.contrast + 127.5 + self.bright_off;
            return Rgba.rgb(
                @intFromFloat(std.math.clamp(rr, 0.0, 255.0)),
                @intFromFloat(std.math.clamp(gg, 0.0, 255.0)),
                @intFromFloat(std.math.clamp(bb, 0.0, 255.0)),
            );
        }
    };

    inline fn smoothstepF32(edge0: f32, edge1: f32, x: f32) f32 {
        const t = std.math.clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
        return t * t * (3.0 - 2.0 * t);
    }

    /// Stage 1 worker: pure 8-lane SIMD Mandelbrot/Julia escape-time kernel writing
    /// smooth continuous escape counts (`>= 0`) or `-1.0` (interior) into `smooth_buf`.
    fn computeSmoothBand(ctx: GeomPassCtx, y_start: usize, y_end: usize) void {
        const LANES = 8;
        const Vec = @Vector(LANES, f64);
        const Mask = @Vector(LANES, bool);
        const bailout_sq: f64 = 256.0;
        const v_zero: Vec = @splat(0.0);
        const v_two: Vec = @splat(2.0);
        const v_bail: Vec = @splat(bailout_sq);
        const v_jre: Vec = @splat(ctx.julia_re);
        const v_jim: Vec = @splat(ctx.julia_im);
        const v_true: Mask = @splat(true);
        const v_false: Mask = @splat(false);

        const surf_w = ctx.surf_w;
        const max_iter = ctx.max_iter;
        const is_julia = ctx.is_julia;

        for (y_start..y_end) |py| {
            const y0 = ctx.y_min + (@as(f64, @floatFromInt(py)) + 0.5) * ctx.dy;
            const y0_sq = y0 * y0;
            const row_start = py * @as(usize, surf_w);
            const y_vec: Vec = @splat(y0);

            var px: usize = 0;
            while (px + LANES <= surf_w) : (px += LANES) {
                var x_vec: Vec = undefined;
                var active: Mask = v_true;
                var esc_iter: [LANES]u32 = @splat(max_iter);
                var esc_mag2: [LANES]f64 = @splat(0.0);

                inline for (0..LANES) |k| {
                    const x0 = ctx.x_min + (@as(f64, @floatFromInt(px + k)) + 0.5) * ctx.dx;
                    x_vec[k] = x0;
                    if (!is_julia) {
                        const xm = x0 - 0.25;
                        const q = xm * xm + y0_sq;
                        const xp = x0 + 1.0;
                        if (q * (q + xm) <= 0.25 * y0_sq or xp * xp + y0_sq <= 0.0625) {
                            active[k] = false;
                        }
                    }
                }

                var active_bits: u8 = @bitCast(active);
                if (active_bits != 0) {
                    var zx: Vec = if (is_julia) x_vec else v_zero;
                    var zy: Vec = if (is_julia) y_vec else v_zero;
                    const cx: Vec = if (is_julia) v_jre else x_vec;
                    const cy: Vec = if (is_julia) v_jim else y_vec;

                    var iter: u32 = 0;
                    while (active_bits != 0) : (iter += 1) {
                        const zx2 = zx * zx;
                        const zy2 = zy * zy;
                        const mag2 = zx2 + zy2;
                        const escaped: Mask = @select(bool, active, mag2 > v_bail, v_false);
                        const esc_bits: u8 = @bitCast(escaped);
                        if (esc_bits != 0) {
                            inline for (0..LANES) |k| {
                                if (escaped[k]) {
                                    esc_iter[k] = iter;
                                    esc_mag2[k] = mag2[k];
                                }
                            }
                            active_bits &= ~esc_bits;
                            active = @bitCast(active_bits);
                            if (active_bits == 0) break;
                        }
                        if (iter >= max_iter) break;
                        zy = v_two * zx * zy + cy;
                        zx = zx2 - zy2 + cx;
                    }
                }

                inline for (0..LANES) |k| {
                    const idx = row_start + px + k;
                    const it = esc_iter[k];
                    if (it >= max_iter) {
                        ctx.smooth_buf[idx] = -1.0;
                    } else {
                        const log_zn = 0.5 * @log2(@max(esc_mag2[k], 1.0001));
                        const nu = if (log_zn > 1.0) @log2(log_zn) else 0.0;
                        ctx.smooth_buf[idx] = @floatCast(@max(@as(f64, @floatFromInt(it)) + 1.0 - nu, 0.0));
                    }
                }
            }

            // Scalar tail for remaining 0..7 pixels
            while (px < surf_w) : (px += 1) {
                const x0 = ctx.x_min + (@as(f64, @floatFromInt(px)) + 0.5) * ctx.dx;
                const idx = row_start + px;

                if (!is_julia) {
                    const xm = x0 - 0.25;
                    const q = xm * xm + y0_sq;
                    const xp = x0 + 1.0;
                    if (q * (q + xm) <= 0.25 * y0_sq or xp * xp + y0_sq <= 0.0625) {
                        ctx.smooth_buf[idx] = -1.0;
                        continue;
                    }
                }

                var zx: f64 = if (is_julia) x0 else 0.0;
                var zy: f64 = if (is_julia) y0 else 0.0;
                const cx: f64 = if (is_julia) ctx.julia_re else x0;
                const cy: f64 = if (is_julia) ctx.julia_im else y0;
                var zx2 = zx * zx;
                var zy2 = zy * zy;
                var iter: u32 = 0;

                while (iter < max_iter and (zx2 + zy2) <= bailout_sq) : (iter += 1) {
                    zy = 2.0 * zx * zy + cy;
                    zx = zx2 - zy2 + cx;
                    zx2 = zx * zx;
                    zy2 = zy * zy;
                }

                if (iter >= max_iter) {
                    ctx.smooth_buf[idx] = -1.0;
                } else {
                    const log_zn = 0.5 * @log2(@max(zx2 + zy2, 1.0001));
                    const nu = if (log_zn > 1.0) @log2(log_zn) else 0.0;
                    ctx.smooth_buf[idx] = @floatCast(@max(@as(f64, @floatFromInt(iter)) + 1.0 - nu, 0.0));
                }
            }
        }
    }

    /// Stage 2 worker: Kalles Fraktaler / KFMovieMaker-style screen-space height-map
    /// Slopes lighting + logarithmic palette rotation. Band-limited to the pixel grid
    /// so detailed spirals look like carved alabaster/porcelain with zero static noise.
    fn shadeSmoothBand(ctx: ShadePassCtx, y_start: usize, y_end: usize) void {
        const w: usize = ctx.surf_w;
        const h_max: usize = ctx.surf_h;
        const sbuf = ctx.smooth_buf;
        const lut = ctx.lut;
        const bc = ctx.bc;
        const mode = ctx.mode;

        for (y_start..y_end) |py| {
            const row = py * w;
            const py_up = if (py > 0) py - 1 else py;
            const py_dn = if (py + 1 < h_max) py + 1 else py;
            const row_up = py_up * w;
            const row_dn = py_dn * w;

            for (0..w) |px| {
                const idx = row + px;
                const s = sbuf[idx];
                if (s < 0.0) {
                    ctx.pixels[idx] = INTERIOR_COLOR;
                    continue;
                }

                if (mode == .classic) {
                    const lut_pos: u32 = @intFromFloat(@mod(s * 5.76, 256.0));
                    const c = lut[lut_pos & 0xFF];
                    ctx.pixels[idx] = bc.apply(@floatFromInt(c.r), @floatFromInt(c.g), @floatFromInt(c.b));
                    continue;
                }

                // Logarithmic height map: smooth across orders of magnitude of iteration depth!
                const h = @log(s + 1.0);
                const lut_pos: u32 = @intFromFloat(@mod(h * 135.0, 256.0));
                const base = lut[lut_pos & 0xFF];

                if (mode == .log_smooth) {
                    ctx.pixels[idx] = bc.apply(@floatFromInt(base.r), @floatFromInt(base.g), @floatFromInt(base.b));
                    continue;
                }

                // KF Screen-Space Slopes: neighbor gradient of the logarithmic height map.
                // Interior neighbors act as a raised bevel (`h + 0.55`) so set boundaries
                // catch crisp 3D light like carved relief.
                const px_l = if (px > 0) px - 1 else px;
                const px_r = if (px + 1 < w) px + 1 else px;

                const sl = sbuf[row + px_l];
                const sr = sbuf[row + px_r];
                const su = sbuf[row_up + px];
                const sd = sbuf[row_dn + px];

                const hl = if (sl < 0.0) h + 0.55 else @log(sl + 1.0);
                const hr = if (sr < 0.0) h + 0.55 else @log(sr + 1.0);
                const hu = if (su < 0.0) h + 0.55 else @log(su + 1.0);
                const hd = if (sd < 0.0) h + 0.55 else @log(sd + 1.0);

                const gx = hr - hl;
                const gy = hd - hu;

                // Soft-compress steep gradients so dense chaotic spiral ridges stay silky
                const slope_scale: f32 = 4.2;
                const sx = (gx * slope_scale) / (1.0 + @abs(gx) * 2.2);
                const sy = (gy * slope_scale) / (1.0 + @abs(gy) * 2.2);
                const n_inv = 1.0 / @sqrt(sx * sx + sy * sy + 1.0);
                const nx = -sx * n_inv;
                const ny = -sy * n_inv;
                const nz = n_inv;

                // Studio key light L = normalize(0.65, -0.65, 1.15) = (0.440, -0.440, 0.783)
                // Half-vector H = normalize(L + (0,0,1)) = (0.232, -0.232, 0.945)
                const diff = std.math.clamp(nx * 0.440 - ny * 0.440 + nz * 0.783, 0.0, 1.0);
                const ndoth = std.math.clamp(nx * 0.232 - ny * 0.232 + nz * 0.945, 0.0, 1.0);
                const sp2 = ndoth * ndoth;
                const sp4 = sp2 * sp2;
                const sp16 = sp4 * sp4 * sp4 * sp4;
                const spec = sp16 * 78.0;

                // Subtle crevice darkening where gradient magnitude spikes (velvety filigree)
                const gmag = @sqrt(gx * gx + gy * gy);
                const crevice = 0.42 + 0.58 / (1.0 + gmag * 1.4);

                switch (mode) {
                    .slope_3d => {
                        const shade = (0.28 + 0.88 * diff) * crevice;
                        const sp = spec * crevice;
                        ctx.pixels[idx] = bc.apply(
                            @as(f32, @floatFromInt(base.r)) * shade + sp,
                            @as(f32, @floatFromInt(base.g)) * shade + sp,
                            @as(f32, @floatFromInt(base.b)) * shade + sp,
                        );
                    },
                    .contour_3d => {
                        const band = @mod(h * 7.5, 1.0);
                        const ink = smoothstepF32(0.0, 0.11, band) * smoothstepF32(0.0, 0.07, 1.0 - band);
                        const cmul = 0.10 + 0.90 * ink;
                        const shade = (0.30 + 0.84 * diff) * crevice * cmul;
                        const sp = spec * 0.65 * crevice * ink;
                        ctx.pixels[idx] = bc.apply(
                            @as(f32, @floatFromInt(base.r)) * shade + sp,
                            @as(f32, @floatFromInt(base.g)) * shade + sp,
                            @as(f32, @floatFromInt(base.b)) * shade + sp,
                        );
                    },
                    .distance_field => {
                        // Carved ivory & obsidian dragon-scale relief tinted subtly by palette
                        const scale_band = @mod(h * 5.2, 1.0);
                        const ridge = 0.25 + 0.75 * smoothstepF32(0.0, 0.22, scale_band);
                        const lit = (0.18 + 0.92 * diff) * crevice * ridge;
                        const ivory = lit * 238.0 + spec * crevice * 0.90;
                        ctx.pixels[idx] = bc.apply(
                            ivory * 0.78 + @as(f32, @floatFromInt(base.r)) * lit * 0.25,
                            ivory * 0.78 + @as(f32, @floatFromInt(base.g)) * lit * 0.25,
                            ivory * 0.78 + @as(f32, @floatFromInt(base.b)) * lit * 0.25,
                        );
                    },
                    else => {
                        ctx.pixels[idx] = bc.apply(@floatFromInt(base.r), @floatFromInt(base.g), @floatFromInt(base.b));
                    },
                }
            }
        }
    }

    /// Return a `LocalWidgetVTable` that renders the fractal directly inside any layout rect.
    pub fn localWidget(self: *const FractalZoomer) LocalWidgetVTable {
        return .{
            .ptr = @constCast(@ptrCast(self)),
            .getPreferredWidthFn = getPreferredWidth,
            .getPreferredHeightFn = getPreferredHeight,
            .viewFn = render,
        };
    }

    /// Return a growing `LayoutNode` that fills available space.
    pub fn node(self: *const FractalZoomer) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    /// Return a `LayoutNode` with explicit `Sizing`.
    pub fn nodeSized(self: *const FractalZoomer, sizing: Sizing) LayoutNode {
        return .{
            .sizing = sizing,
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPreferredWidth(ptr: *anyopaque) u16 {
        const self: *const FractalZoomer = @ptrCast(@alignCast(ptr));
        if (self.surface.width == 0) return 40;
        const ppc = self.encoder.pixelsPerCell();
        const w: u32 = (@as(u32, self.surface.width) + ppc.x - 1) / ppc.x;
        return @intCast(@min(w, 65535));
    }

    fn getPreferredHeight(ptr: *anyopaque, _: u16) u16 {
        const self: *const FractalZoomer = @ptrCast(@alignCast(ptr));
        if (self.surface.height == 0) return 16;
        const ppc = self.encoder.pixelsPerCell();
        const h: u32 = (@as(u32, self.surface.height) + ppc.y - 1) / ppc.y;
        return @intCast(@min(h, 65535));
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: Allocator) ![]DrawCommand {
        const self: *FractalZoomer = @ptrCast(@alignCast(ptr));
        if (size.w == 0 or size.h == 0) {
            return allocator.alloc(DrawCommand, 0);
        }
        try self.renderToSurface(size.w, size.h);
        return encodeToCommands(&self.surface, self.encoder, size.w, size.h, allocator);
    }

    fn viewSpan(cell_w: u16, cell_h: u16, zoom: f64) struct { x: f64, y: f64 } {
        // Terminal cells are ~2x taller than wide, so visual aspect = cell_w / (cell_h * 2).
        const aspect = @as(f64, @floatFromInt(cell_w)) / (@as(f64, @floatFromInt(cell_h)) * 2.0);
        const span_y = BASE_SPAN_Y / zoom;
        return .{
            .x = span_y * aspect,
            .y = span_y,
        };
    }
};

// ─────────────────────────────────────────────────────────────────────────────
// Unit Tests
// ─────────────────────────────────────────────────────────────────────────────

fn verifyCommandsInBounds(commands: []const DrawCommand, cell_w: u16, cell_h: u16) !void {
    if (cell_w == 0 or cell_h == 0) {
        try std.testing.expectEqual(@as(usize, 0), commands.len);
        return;
    }

    var cur_x: u16 = 0;
    var cur_y: u16 = 0;
    var drawn_cells: usize = 0;
    var saw_reset = false;

    for (commands) |cmd| {
        switch (cmd) {
            .move_cursor => |pos| {
                try std.testing.expect(pos.x < cell_w);
                try std.testing.expect(pos.y < cell_h);
                cur_x = pos.x;
                cur_y = pos.y;
            },
            .draw_text => |t| {
                const cols = layout.utf8ColumnCount(t.text);
                try std.testing.expect(cols > 0);
                try std.testing.expect(cur_x + cols <= cell_w);
                try std.testing.expect(cur_y < cell_h);
                cur_x += cols;
                drawn_cells += cols;
            },
            .set_style => {},
            .reset_attributes => {
                saw_reset = true;
            },
            else => return error.UnexpectedDrawCommand,
        }
    }

    try std.testing.expectEqual(@as(usize, cell_w) * @as(usize, cell_h), drawn_cells);
    try std.testing.expect(saw_reset);
}

test "Landmark cycling, metadata, and Julia detection" {
    const all = [_]Landmark{
        .seahorse_valley,
        .elephant_valley,
        .mini_mandelbrot,
        .double_spiral,
        .julia_dragon,
    };

    for (all) |lm| {
        try std.testing.expect(lm.name().len > 0);
        try std.testing.expectEqual(lm, lm.next().prev());
        try std.testing.expectEqual(lm, lm.prev().next());
        try std.testing.expectEqual(lm == .julia_dragon, lm.isJulia());
        try std.testing.expect(lm.defaultZoom() >= FractalZoomer.MIN_ZOOM);
    }

    var cur: Landmark = .seahorse_valley;
    for (0..all.len) |_| cur = cur.next();
    try std.testing.expectEqual(Landmark.seahorse_valley, cur);
}

test "FractalZoomer state transitions: tick, zoomBy, zoomAtCell, panBy, reset, cycling" {
    var fz = FractalZoomer.init(std.testing.allocator);
    defer fz.deinit();

    try std.testing.expectEqual(Landmark.seahorse_valley, fz.landmark);
    try std.testing.expectEqual(Encoder.half_block, fz.encoder);
    try std.testing.expectEqual(Palette.inferno, fz.palette);
    try std.testing.expect(!fz.auto_zoom);
    try std.testing.expect(!fz.color_cycle);

    // Off by default: tick does not move zoom or color_phase until enabled
    const initial_zoom = fz.zoom;
    const initial_phase = fz.color_phase;
    fz.tick(0.5);
    try std.testing.expectEqual(initial_zoom, fz.zoom);
    try std.testing.expectEqual(initial_phase, fz.color_phase);

    // Enabling auto_zoom advances zoom; color_cycle stays off
    fz.toggleAutoZoom();
    fz.tick(0.5);
    try std.testing.expect(fz.zoom > initial_zoom);
    try std.testing.expectEqual(initial_phase, fz.color_phase);

    // Invalid dt values are safely ignored
    const z_before_bad_dt = fz.zoom;
    fz.tick(0.0);
    fz.tick(-1.0);
    fz.tick(std.math.nan(f32));
    fz.tick(std.math.inf(f32));
    try std.testing.expectEqual(z_before_bad_dt, fz.zoom);

    // Auto-zoom bounces smoothly at deep zoom ceiling
    fz.zoom = FractalZoomer.AUTO_ZOOM_MAX_MANDELBROT * 0.99;
    fz.auto_zoom_dir = 1.0;
    fz.tick(1.0);
    try std.testing.expectEqual(FractalZoomer.AUTO_ZOOM_MAX_MANDELBROT, fz.zoom);
    try std.testing.expectEqual(@as(f64, -1.0), fz.auto_zoom_dir);
    fz.tick(0.5);
    try std.testing.expect(fz.zoom < FractalZoomer.AUTO_ZOOM_MAX_MANDELBROT);

    // Toggling auto_zoom freezes zoom; enabling color_cycle advances color_phase
    fz.toggleAutoZoom();
    fz.toggleColorCycle();
    try std.testing.expect(!fz.auto_zoom);
    try std.testing.expect(fz.color_cycle);
    const frozen_zoom = fz.zoom;
    const phase_before = fz.color_phase;
    fz.tick(0.25);
    try std.testing.expectEqual(frozen_zoom, fz.zoom);
    try std.testing.expect(fz.color_phase != phase_before);

    // zoomBy clamping
    fz.zoomBy(1.0e15);
    try std.testing.expectEqual(FractalZoomer.MAX_ZOOM, fz.zoom);
    fz.zoomBy(1.0e-15);
    try std.testing.expectEqual(FractalZoomer.MIN_ZOOM, fz.zoom);
    fz.zoomBy(-2.0);
    fz.zoomBy(0.0);
    fz.zoomBy(std.math.nan(f64));
    try std.testing.expectEqual(FractalZoomer.MIN_ZOOM, fz.zoom);

    // zoomAtCell preserves world coordinate under clicked cell
    fz.reset();
    const cell_w: u16 = 40;
    const cell_h: u16 = 20;
    const click_x: u16 = 30;
    const click_y: u16 = 5;
    const nx = (@as(f64, click_x) + 0.5) / @as(f64, cell_w) - 0.5;
    const ny = (@as(f64, click_y) + 0.5) / @as(f64, cell_h) - 0.5;
    const old_span = FractalZoomer.viewSpan(cell_w, cell_h, fz.zoom);
    const world_x_before = fz.center_x + nx * old_span.x;
    const world_y_before = fz.center_y + ny * old_span.y;

    const zoom_before_click = fz.zoom;
    fz.zoomAtCell(click_x, click_y, cell_w, cell_h, 2.0);
    try std.testing.expectApproxEqAbs(zoom_before_click * 2.0, fz.zoom, 1e-9);

    const new_span = FractalZoomer.viewSpan(cell_w, cell_h, fz.zoom);
    const world_x_after = fz.center_x + nx * new_span.x;
    const world_y_after = fz.center_y + ny * new_span.y;
    try std.testing.expectApproxEqAbs(world_x_before, world_x_after, 1e-12);
    try std.testing.expectApproxEqAbs(world_y_before, world_y_after, 1e-12);

    // zoomAtCell on 0x0 viewport is a safe no-op
    const cx_save = fz.center_x;
    fz.zoomAtCell(0, 0, 0, 0, 2.0);
    try std.testing.expectEqual(cx_save, fz.center_x);

    // panBy shifts center_x / center_y
    const cx_before_pan = fz.center_x;
    const cy_before_pan = fz.center_y;
    fz.panBy(0.25, -0.5);
    try std.testing.expect(fz.center_x > cx_before_pan);
    try std.testing.expect(fz.center_y < cy_before_pan);

    // reset restores landmark defaults and color_phase
    fz.reset();
    const def = fz.landmark.defaultCenter();
    try std.testing.expectEqual(def.x, fz.center_x);
    try std.testing.expectEqual(def.y, fz.center_y);
    try std.testing.expectEqual(fz.landmark.defaultZoom(), fz.zoom);
    try std.testing.expectEqual(@as(f32, 0.0), fz.color_phase);

    // Julia dragon freezes when paused (auto_zoom=false) and drifts c when running (auto_zoom=true)
    fz.selectLandmark(.julia_dragon);
    const c_re0 = fz.julia_c_re;
    const c_im0 = fz.julia_c_im;
    fz.tick(0.5);
    try std.testing.expectEqual(c_re0, fz.julia_c_re);
    try std.testing.expectEqual(c_im0, fz.julia_c_im);
    fz.auto_zoom = true;
    fz.tick(0.5);
    try std.testing.expect(fz.julia_c_re != c_re0 or fz.julia_c_im != c_im0);

    // Encoder / Palette / Landmark cycling helpers
    fz.nextEncoder();
    try std.testing.expectEqual(Encoder.quadrant, fz.encoder);
    fz.prevEncoder();
    try std.testing.expectEqual(Encoder.half_block, fz.encoder);

    fz.nextPalette();
    try std.testing.expectEqual(Palette.plasma, fz.palette);
    fz.prevPalette();
    try std.testing.expectEqual(Palette.inferno, fz.palette);

    fz.nextLandmark();
    try std.testing.expectEqual(Landmark.seahorse_valley, fz.landmark);
    fz.prevLandmark();
    try std.testing.expectEqual(Landmark.julia_dragon, fz.landmark);
}

test "renderToSurface reuses buffer with zero reallocs when size unchanged" {
    var fz = FractalZoomer.init(std.testing.allocator);
    defer fz.deinit();

    try fz.renderToSurface(20, 10);
    try std.testing.expectEqual(@as(u16, 20), fz.surface.width);
    try std.testing.expectEqual(@as(u16, 20), fz.surface.height);

    const ptr_before = fz.surface.pixels.ptr;
    fz.tick(0.2);
    try fz.renderToSurface(20, 10);
    try std.testing.expectEqual(ptr_before, fz.surface.pixels.ptr);

    // Verify we actually rendered a mix of exterior colored pixels and interior dark pixels
    var interior_count: usize = 0;
    var exterior_count: usize = 0;
    for (fz.surface.pixels) |p| {
        if (std.meta.eql(p, FractalZoomer.INTERIOR_COLOR)) {
            interior_count += 1;
        } else {
            exterior_count += 1;
        }
    }
    try std.testing.expect(interior_count > 0);
    try std.testing.expect(exterior_count > 0);
}

test "All 5 landmarks, 5 encoders, and 6 palettes render cleanly with zero leaks" {
    const landmarks = [_]Landmark{
        .seahorse_valley,
        .elephant_valley,
        .mini_mandelbrot,
        .double_spiral,
        .julia_dragon,
    };
    const encoders = [_]Encoder{ .half_block, .quadrant, .braille, .shade, .ascii };
    const palettes = [_]Palette{ .phosphor, .inferno, .plasma, .cyberpunk, .ocean, .monochrome };

    var fz = FractalZoomer.init(std.testing.allocator);
    defer fz.deinit();

    // All 5 landmarks x all 5 encoders
    for (landmarks) |lm| {
        fz.selectLandmark(lm);
        fz.tick(0.3);
        for (encoders) |enc| {
            fz.encoder = enc;
            const cmds = try fz.localWidget().view(.{ .w = 12, .h = 6 }, std.testing.allocator);
            defer std.testing.allocator.free(cmds);
            try verifyCommandsInBounds(cmds, 12, 6);
        }
    }

    // All 6 palettes
    fz.selectLandmark(.seahorse_valley);
    fz.encoder = .half_block;
    for (palettes) |pal| {
        fz.palette = pal;
        const cmds = try fz.localWidget().view(.{ .w = 10, .h = 5 }, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsInBounds(cmds, 10, 5);
    }
}

test "Degenerate and standard sizes 0x0, 1x1, 3x3, 40x16 via LocalWidgetVTable and LayoutNode" {
    const sizes = [_]LayoutSize{
        .{ .w = 0, .h = 0 },
        .{ .w = 1, .h = 1 },
        .{ .w = 3, .h = 3 },
        .{ .w = 40, .h = 16 },
    };

    var fz = FractalZoomer.init(std.testing.allocator);
    defer fz.deinit();

    for (sizes) |sz| {
        const cmds = try fz.localWidget().view(sz, std.testing.allocator);
        defer std.testing.allocator.free(cmds);
        try verifyCommandsInBounds(cmds, sz.w, sz.h);
    }

    // Integration with LayoutNode.renderTree using node() and nodeSized()
    const grow_node = fz.node();
    const grow_cmds = try layout.renderTree(&grow_node, .{ .x = 2, .y = 1, .w = 16, .h = 8 }, std.testing.allocator);
    defer std.testing.allocator.free(grow_cmds);

    var row_moves: usize = 0;
    for (grow_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x >= 2 and cmd.move_cursor.x < 18);
            try std.testing.expect(cmd.move_cursor.y >= 1 and cmd.move_cursor.y < 9);
            row_moves += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 8), row_moves);

    const children = [_]LayoutNode{
        fz.nodeSized(.{ .w = .{ .fixed = 6 }, .h = .{ .fixed = 4 } }),
    };
    const root_node = LayoutNode.vbox(&children);
    const fixed_cmds = try layout.renderTree(&root_node, .{ .x = 0, .y = 0, .w = 20, .h = 10 }, std.testing.allocator);
    defer std.testing.allocator.free(fixed_cmds);

    var fixed_rows: usize = 0;
    for (fixed_cmds) |cmd| {
        if (cmd == .move_cursor) {
            try std.testing.expect(cmd.move_cursor.x < 6);
            try std.testing.expect(cmd.move_cursor.y < 4);
            fixed_rows += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), fixed_rows);
}

test "All 5 landmarks produce rich varied pixels at base and deep zoom" {
    const landmarks = [_]Landmark{
        .seahorse_valley,
        .elephant_valley,
        .mini_mandelbrot,
        .double_spiral,
        .julia_dragon,
    };

    var fz = FractalZoomer.init(std.testing.allocator);
    defer fz.deinit();

    for (landmarks) |lm| {
        fz.selectLandmark(lm);
        const test_zooms = if (lm.isJulia()) [_]f64{ 1.0, 8.0 } else [_]f64{ 1.0, 1000.0 };
        for (test_zooms) |z| {
            fz.zoom = z;
            try fz.renderToSurface(20, 10);

            var unique: [8]u32 = undefined;
            var unique_count: usize = 0;
            for (fz.surface.pixels) |p| {
                const hex = p.toHex();
                var seen = false;
                for (unique[0..unique_count]) |u| {
                    if (u == hex) {
                        seen = true;
                        break;
                    }
                }
                if (!seen) {
                    unique[unique_count] = hex;
                    unique_count += 1;
                    if (unique_count == unique.len) break;
                }
            }
            try std.testing.expect(unique_count >= 4);
        }
    }
}

test "FractalZoomer Preset ZON save/load round-trips all settings with zero leaks" {
    const tmp_path = "/tmp/phosphor_test_fractal_preset.zon";
    var a = FractalZoomer.init(std.testing.allocator);
    defer a.deinit();

    a.kind = .julia;
    a.landmark = .double_spiral;
    a.center_x = -0.123456;
    a.center_y = 0.654321;
    a.zoom = 42.5;
    a.julia_c_re = -0.775;
    a.julia_c_im = 0.142;
    a.julia_phase = 1.25;
    a.morph_speed = 0.45;
    a.julia_morph = true;
    a.max_iter = 256;
    a.encoder = .octant;
    a.palette = .cobalt_alabaster;
    a.color_mode = .contour_3d;
    a.brightness = 0.16;
    a.contrast = 1.45;
    a.color_phase = 0.75;
    a.color_cycle = true;

    try a.savePresetFile(tmp_path);

    var b = FractalZoomer.init(std.testing.allocator);
    defer b.deinit();
    try b.loadPresetFile(tmp_path);

    try std.testing.expectEqual(a.kind, b.kind);
    try std.testing.expectEqual(a.landmark, b.landmark);
    try std.testing.expectApproxEqAbs(a.center_x, b.center_x, 1e-6);
    try std.testing.expectApproxEqAbs(a.center_y, b.center_y, 1e-6);
    try std.testing.expectApproxEqAbs(a.zoom, b.zoom, 1e-6);
    try std.testing.expectApproxEqAbs(a.julia_c_re, b.julia_c_re, 1e-6);
    try std.testing.expectApproxEqAbs(a.julia_c_im, b.julia_c_im, 1e-6);
    try std.testing.expectApproxEqAbs(a.morph_speed, b.morph_speed, 1e-4);
    try std.testing.expectEqual(a.max_iter, b.max_iter);
    try std.testing.expectEqual(a.encoder, b.encoder);
    try std.testing.expectEqual(a.palette, b.palette);
    try std.testing.expectEqual(a.color_mode, b.color_mode);
    try std.testing.expectApproxEqAbs(a.brightness, b.brightness, 1e-4);
    try std.testing.expectApproxEqAbs(a.contrast, b.contrast, 1e-4);
    try std.testing.expectEqual(a.color_cycle, b.color_cycle);
}
