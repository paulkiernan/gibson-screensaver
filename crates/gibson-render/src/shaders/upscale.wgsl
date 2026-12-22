// gibson-render shaders/upscale.wgsl
// Stretch the finished frame over the whole window when it was rendered below window size.
//
// A plain bilinear resample. An sRGB source decodes on sample and an sRGB target encodes on
// store, so the filter runs on linear values; a non-sRGB pair passes the encoded values through.

struct VsIn {
    @location(0) pos: vec2<f32>,
}
struct VsOut {
    @builtin(position) clip: vec4<f32>,
    @location(0) uv: vec2<f32>,
}
struct FsIn {
    @location(0) uv: vec2<f32>,
}

@group(0) @binding(0) var frame_tex: texture_2d<f32>;
@group(0) @binding(1) var frame_smp: sampler;

@vertex
fn vs_main(in: VsIn) -> VsOut {
    var out: VsOut;
    out.clip = vec4<f32>(in.pos, 0.0, 1.0);
    out.uv = vec2<f32>(in.pos.x * 0.5 + 0.5, 0.5 - in.pos.y * 0.5);
    return out;
}

@fragment
fn fs_main(in: FsIn) -> @location(0) vec4<f32> {
    return vec4<f32>(textureSampleLevel(frame_tex, frame_smp, in.uv, 0.0).rgb, 1.0);
}
