//! 2D Game / Sprite Sandbox Widget (Tab 7 — Graphics, item 5).
const std = @import("std");
const phosphor = @import("phosphor");

const LayoutNode = phosphor.LayoutNode;
const LocalWidgetVTable = phosphor.LocalWidgetVTable;
const LayoutSize = phosphor.LayoutSize;
const DrawCommand = phosphor.DrawCommand;
const draw2d = phosphor.gfx.draw;
const Sprite = phosphor.Sprite;
const SpriteAnim = phosphor.SpriteAnim;
const ParticleEmitter = phosphor.ParticleEmitter;
const Camera2D = phosphor.Camera2D;

pub const SPRITE_W: u16 = 10;
pub const SPRITE_H: u16 = 8;

fn makeBotFrame(comptime frame: u8) [SPRITE_W * SPRITE_H]phosphor.Rgba {
    const _0 = phosphor.Rgba.transparent;
    const C = phosphor.Rgba.fromHex(0x44EEFF); // cyan visor
    const B = phosphor.Rgba.fromHex(0x3B82F6); // body blue
    const L = phosphor.Rgba.fromHex(0x93C5FD); // highlight
    const F = if (frame == 0) phosphor.Rgba.fromHex(0xFFAA22) else phosphor.Rgba.fromHex(0xFF5533); // thruster flame
    const G = phosphor.Rgba.fromHex(0xFFE066); // core glow
    return .{
        _0, _0, _0, L,                         L,  L,  L,                         _0, _0, _0,
        _0, _0, B,  L,                         L,  L,  L,                         B,  _0, _0,
        _0, B,  B,  C,                         C,  C,  C,                         B,  B,  _0,
        _0, B,  B,  C,                         G,  G,  C,                         B,  B,  _0,
        L,  B,  B,  B,                         B,  B,  B,                         B,  B,  L,
        _0, _0, B,  B,                         B,  B,  B,                         B,  _0, _0,
        _0, _0, _0, F,                         _0, _0, F,                         _0, _0, _0,
        _0, _0, _0, if (frame == 0) G else _0, _0, _0, if (frame == 0) G else _0, _0, _0, _0,
    };
}

const BOT_FRAME_0 = makeBotFrame(0);
const BOT_FRAME_1 = makeBotFrame(1);
pub const BOT_SPRITES = [_]Sprite{
    .{ .width = SPRITE_W, .height = SPRITE_H, .pixels = &BOT_FRAME_0, .anchor_x = 0.5, .anchor_y = 0.5 },
    .{ .width = SPRITE_W, .height = SPRITE_H, .pixels = &BOT_FRAME_1, .anchor_x = 0.5, .anchor_y = 0.5 },
};

pub const SpriteSandbox = struct {
    surface: phosphor.Surface,
    post_buffer: phosphor.PostBuffer,
    post_preset: phosphor.PostPreset = .none,
    encoder: phosphor.Encoder = .octant,
    anim: SpriteAnim = .{ .frames = &BOT_SPRITES, .fps = 6.0, .mode = .loop },
    emitter: ParticleEmitter,
    camera: Camera2D = .{},
    elapsed: f32 = 0.0,
    running: bool = false,
    burst_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) SpriteSandbox {
        return .{
            .surface = phosphor.Surface.init(allocator),
            .post_buffer = phosphor.PostBuffer.init(allocator),
            .emitter = ParticleEmitter.init(.{
                .gravity = 36.0,
                .drag = 0.96,
                .min_speed = 16.0,
                .max_speed = 58.0,
                .min_life = 0.40,
                .max_life = 1.05,
                .palette = .inferno,
                .size = 2,
            }),
        };
    }

    pub fn deinit(self: *SpriteSandbox) void {
        self.post_buffer.deinit();
        self.surface.deinit();
    }

    pub fn tick(self: *SpriteSandbox, dt: f32) void {
        const step = @min(dt, 0.1);
        if (self.running) {
            self.elapsed += step;
        }
        self.emitter.tick(step);
        self.camera.tick(step);
    }

    pub fn triggerBurstAtCell(self: *SpriteSandbox, local_x: u16, local_y: u16, cell_w: u16, cell_h: u16) void {
        if (cell_w == 0 or cell_h == 0) return;
        const ppc = self.encoder.pixelsPerCell();
        const px_w: f32 = @floatFromInt(@as(usize, cell_w) * @as(usize, ppc.x));
        const px_h: f32 = @floatFromInt(@as(usize, cell_h) * @as(usize, ppc.y));
        const fx = (@as(f32, @floatFromInt(local_x)) + 0.5) / @as(f32, @floatFromInt(cell_w)) * px_w - px_w * 0.5;
        const fy = (@as(f32, @floatFromInt(local_y)) + 0.5) / @as(f32, @floatFromInt(cell_h)) * px_h - px_h * 0.5;
        self.emitter.burst(fx, fy, 36);
        self.camera.triggerShake(3.2, 0.28);
        self.burst_count += 1;
        self.running = true;
    }

    pub fn localWidget(self: *const SpriteSandbox) LocalWidgetVTable {
        return .{
            .ptr = @ptrCast(@constCast(self)),
            .getPreferredWidthFn = getPrefW,
            .getPreferredHeightFn = getPrefH,
            .viewFn = render,
        };
    }

    pub fn node(self: *const SpriteSandbox) LayoutNode {
        return .{
            .sizing = .{ .w = .{ .grow = .{} }, .h = .{ .grow = .{} } },
            .content = .{ .local_widget = self.localWidget() },
        };
    }

    fn getPrefW(_: *anyopaque) u16 {
        return 40;
    }

    fn getPrefH(_: *anyopaque, _: u16) u16 {
        return 14;
    }

    fn render(ptr: *anyopaque, size: LayoutSize, allocator: std.mem.Allocator) ![]DrawCommand {
        const self: *SpriteSandbox = @ptrCast(@alignCast(ptr));
        if (size.w == 0 or size.h == 0) return allocator.alloc(DrawCommand, 0);
        const ppc = self.encoder.pixelsPerCell();
        const pw: u16 = @intCast(@min(@as(usize, size.w) * @as(usize, ppc.x), 65535));
        const ph: u16 = @intCast(@min(@as(usize, size.h) * @as(usize, ppc.y), 65535));
        try self.surface.resize(pw, ph);
        self.surface.clear(phosphor.Rgba.transparent);

        const fw: f32 = @floatFromInt(pw);
        const fh: f32 = @floatFromInt(ph);

        // 1. Deep twilight gradient sky
        draw2d.drawGradientRect(&self.surface, 0, 0, pw, ph, phosphor.Palette.ocean.gradient(), true);
        // Darken sky slightly for neon contrast
        for (self.surface.pixels) |*p| {
            p.r = @intCast(@as(u16, p.r) / 4);
            p.g = @intCast(@as(u16, p.g) / 4);
            p.b = @intCast(@as(u16, p.b) / 3);
        }

        // 2. Glowing moon (fillCircle + soft halo)
        const moon_pos = self.camera.worldToScreen(fw * 0.28, -fh * 0.26, pw, ph);
        draw2d.fillCircle(&self.surface, moon_pos.x, moon_pos.y, @max(@as(i32, @intFromFloat(fh * 0.14)), 4), phosphor.Rgba.rgba(255, 220, 120, 55));
        draw2d.fillCircle(&self.surface, moon_pos.x, moon_pos.y, @max(@as(i32, @intFromFloat(fh * 0.085)), 3), phosphor.Rgba.fromHex(0xFFEEAA));

        // 3. Distant low-poly mountain silhouette (fillPolygon)
        const m_pts = [_]phosphor.gfx.Point2D{
            .{ .x = 0.0, .y = fh },
            .{ .x = fw * 0.18, .y = fh * 0.56 },
            .{ .x = fw * 0.38, .y = fh * 0.72 },
            .{ .x = fw * 0.62, .y = fh * 0.48 },
            .{ .x = fw * 0.84, .y = fh * 0.68 },
            .{ .x = fw, .y = fh * 0.58 },
            .{ .x = fw, .y = fh },
        };
        draw2d.fillPolygon(&self.surface, &m_pts, phosphor.Rgba.rgba(18, 28, 52, 230));

        // 4. Floating neon platform (fillRoundedRect + Bezier energy arc)
        const plat_pos = self.camera.worldToScreen(0.0, fh * 0.24, pw, ph);
        const plat_w: i32 = @max(@as(i32, @intFromFloat(fw * 0.42)), 12);
        const plat_h: i32 = @max(@as(i32, @intFromFloat(fh * 0.09)), 4);
        draw2d.fillRoundedRect(&self.surface, plat_pos.x - @divTrunc(plat_w, 2), plat_pos.y, plat_w, plat_h, 3, phosphor.Rgba.fromHex(0x1E3A5F));
        const px0: f32 = @floatFromInt(plat_pos.x - @divTrunc(plat_w, 2));
        const px1: f32 = @floatFromInt(plat_pos.x + @divTrunc(plat_w, 2));
        const py0: f32 = @floatFromInt(plat_pos.y);
        const pcx: f32 = @floatFromInt(plat_pos.x);
        const pcy: f32 = py0 - @max(fh * 0.10, 4.0);
        draw2d.drawQuadraticBezier(
            &self.surface,
            px0,
            py0,
            pcx,
            pcy,
            px1,
            py0,
            phosphor.Rgba.rgba(68, 238, 255, 180),
        );

        // 5. Animated Phosphor Bot Sprite bobbing along a figure-8 flight path
        const bot_wx = @sin(self.elapsed * 1.45) * (fw * 0.24);
        const bot_wy = @sin(self.elapsed * 2.9) * (fh * 0.11) - fh * 0.04;
        const bot_pos = self.camera.worldToScreen(bot_wx, bot_wy, pw, ph);
        const facing_left = @cos(self.elapsed * 1.45) < 0.0;
        if (self.anim.frameAt(self.elapsed)) |spr| {
            spr.blit(&self.surface, bot_pos.x, bot_pos.y, .{
                .flip_x = facing_left,
                .scale = if (pw >= 90) 2 else 1,
            });
        }

        // 6. ParticleEmitter bursts
        self.emitter.draw(&self.surface, self.camera);

        if (self.post_preset != .none) {
            try self.post_buffer.apply(&self.surface, self.post_preset.config());
        }
        return phosphor.gfx.encodeToCommands(&self.surface, self.encoder, size.w, size.h, allocator);
    }
};
