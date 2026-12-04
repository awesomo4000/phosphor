const std = @import("std");

pub const surface = @import("surface.zig");
pub const encoders = @import("encoders.zig");
pub const dither = @import("dither.zig");
pub const post = @import("post.zig");
pub const obj = @import("obj.zig");
pub const draw = @import("draw.zig");
pub const sprite = @import("sprite.zig");
pub const demos = struct {
    pub const fractal = @import("demos/fractal.zig");
    pub const three_d = @import("demos/three_d.zig");
    pub const diode = @import("demos/diode.zig");
};

pub const Rgba = surface.Rgba;
pub const Surface = surface.Surface;
pub const DepthBuffer = surface.DepthBuffer;
pub const Encoder = encoders.Encoder;
pub const PixelView = encoders.PixelView;
pub const encodeToCommands = encoders.encodeToCommands;
pub const DitherMode = dither.DitherMode;
pub const WashBuffer = dither.WashBuffer;
pub const PostConfig = post.PostConfig;
pub const PostBuffer = post.PostBuffer;
pub const PostPreset = post.Preset;
pub const PostTint = post.Tint;
pub const ObjMesh = obj.ObjMesh;
pub const Point2D = draw.Point;
pub const Sprite = sprite.Sprite;
pub const SpriteAnim = sprite.SpriteAnim;
pub const ParticleEmitter = sprite.ParticleEmitter;
pub const EmitterConfig = sprite.EmitterConfig;
pub const Camera2D = sprite.Camera2D;
pub const FractalZoomer = demos.fractal.FractalZoomer;
pub const FractalKind = demos.fractal.FractalKind;
pub const FractalColorMode = demos.fractal.FractalColorMode;
pub const FractalLandmark = demos.fractal.Landmark;
pub const ThreeDRenderer = demos.three_d.ThreeDRenderer;
pub const MeshKind = demos.three_d.MeshKind;
pub const ShadingMode = demos.three_d.ShadingMode;
pub const DiodeSim = demos.diode.DiodeSim;

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(demos);
}
