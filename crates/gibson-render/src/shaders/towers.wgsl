// gibson-render shaders/towers.wgsl
// Instanced translucent tower boxes. Five faces per tower (four sides + top); color pass depth writes off,
// cull off so back faces bleed text through the glass; premultiplied-alpha blending. The unit
// box is mapped to [0, instance height] in y so one geometry serves towers of every height
// (TOWER_HEIGHT_MIN..=TOWER_HEIGHT). Side faces are split into vertical bands of constant texel
// density: bands = round(height / 38), each band covering an equal slice of the face and
// sampling a different panel layer `(face_layer + band * 7) % 32`, so text stays the same size
// on short and tall towers and nothing repeats vertically.
//
// All block animation (variant cycling, top-down redraw wipes, sweeping highlight bars) is
// computed here from the atlas channels: R = glyph coverage, G = block-local v (0 top ..= 1
// bottom), B = block id, A = block coverage. Layer p is panel p variant A, layer p+32 variant B;
// a block flips variants every time its cycle counter increments.
//
// Height treatment: the glass is lit from the floor up. Emission carries a base glow (strongest
// at the floor, e-folding away with height) and the body opacity thins toward the top, while the
// glass edge rim and the block text keep their full strength - so the top of a tower reads as a
// bright outline around translucent glass instead of dissolving into the fog.
//
// Siege: each instance carries `siege_t` (0 = normal, 1 = siege). Both palettes arrive in the
// uniform and every tower picks its own point along the blend, body, text and highlight alike,
// so a siege rolls through the city one building at a time.
//
// WebGL2 notes: no fwidth / implicit-LOD texture samples inside non-uniform control flow; the
// resolved layer index is sampled with one explicit-LOD textureSampleLevel call.

struct FrameUniform {
    view_proj: mat4x4<f32>,
    prev_view_proj: mat4x4<f32>,
    inv_view_proj: mat4x4<f32>,
    camera_pos: vec4<f32>,
    tower_body_normal: vec4<f32>,
    tower_text_normal: vec4<f32>,
    highlight_normal: vec4<f32>,
    floor_trace: vec4<f32>,
    floor_pad: vec4<f32>,
    pulse: vec4<f32>,
    haze: vec4<f32>,
    time_fog_grid: vec4<f32>,
    resolution: vec4<f32>,
    fx: vec4<f32>,
    post: vec4<f32>,
    tower_body_siege: vec4<f32>,
    tower_text_siege: vec4<f32>,
    highlight_siege: vec4<f32>,
    signal: vec4<f32>,
}
@group(0) @binding(0) var<uniform> u: FrameUniform;
@group(0) @binding(1) var atlas_tex: texture_2d_array<f32>;
@group(0) @binding(2) var atlas_smp: sampler;

const ATLAS_W: i32 = 256;
const ATLAS_H: i32 = 768;
const TOWER_W: f32 = 6.0; // half width / half depth of a tower
// Panel height in world units one band covers on a tower of the reference height.
const BAND_UNITS: f32 = 38.0;
const PANELS: u32 = 32u;
// Band-to-panel stride: consecutive bands read panels (face_layer + band*7) % 32, which walks
// the whole panel ring in 32/7 steps and keeps adjacent bands on unrelated panels.
const BAND_STEP: u32 = 7u;
// Faces farther than this skip text sampling entirely (see the cost-control branch below).
const FAR_TEXT_CUTOFF: f32 = 450.0;

// Base glow: emission gain at the floor and at the top, and how fast it falls off between.
const GLOW_BASE: f32 = 2.9;
const GLOW_TOP: f32 = 0.42;
const GLOW_FALLOFF: f32 = 4.8;
// Glass opacity at the top, as a fraction of the palette alpha at the floor.
const TOP_ALPHA: f32 = 0.16;

// Deterministic scalar hashes (no sin; WebGL2-safe mediump-friendly).
fn hash1(p: f32) -> f32 {
    var q = fract(p * 0.1031);
    q = q * (q + 33.33);
    return fract(q * (q + 91.77));
}
fn hash2(a: f32, b: f32) -> f32 {
    var p3 = vec3<f32>(a, b, a) * 0.1031;
    p3 = fract(p3);
    p3 = p3 + dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

struct VsIn {
    @location(0) pos: vec3<f32>, // local unit box, -1..1
    @location(1) face: u32,      // 0..3 = +x,-x,+z,-z; 4 = top
    @location(2) uv: vec2<f32>,
    @location(3) inst_pos: vec3<f32>,
    @location(4) anim_phase: f32,
    @location(5) face_layers: vec4<u32>,
    @location(6) top_layer: u32,
    @location(7) highlight_block: u32,
    @location(8) highlight_t: f32,
    @location(9) height: f32,
    @location(10) siege_t: f32,
};
struct VsOut {
    @builtin(position) clip: vec4<f32>,
    @location(0) world: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) @interpolate(flat) face: u32,
    @location(3) @interpolate(flat) face_layers: vec4<u32>,
    @location(4) @interpolate(flat) top_layer: u32,
    @location(5) @interpolate(flat) highlight_block: u32,
    @location(6) @interpolate(flat) highlight_t: f32,
    @location(7) @interpolate(flat) anim_phase: f32,
    @location(8) @interpolate(flat) height: f32,
    @location(9) @interpolate(flat) siege_t: f32,
};

@vertex
fn vs_main(in: VsIn) -> VsOut {
    // Map the unit box onto [base_y, base_y + height]: local y = -1 at the floor, +1 at the top.
    let h = max(in.height, 1.0);
    let wy = (in.pos.y * 0.5 + 0.5) * h;
    let world = vec3<f32>(in.pos.x * TOWER_W, wy, in.pos.z * TOWER_W) + in.inst_pos;
    var out: VsOut;
    out.clip = u.view_proj * vec4<f32>(world, 1.0);
    out.world = world;
    // The two X faces share geometry UVs. Reverse +X so every outer face reads left to right.
    out.uv = vec2<f32>(select(in.uv.x, 1.0 - in.uv.x, in.face == 0u), in.uv.y);
    out.face = in.face;
    out.face_layers = in.face_layers;
    out.top_layer = in.top_layer;
    out.highlight_block = in.highlight_block;
    out.highlight_t = in.highlight_t;
    out.anim_phase = in.anim_phase;
    out.height = h;
    out.siege_t = in.siege_t;
    return out;
}

// Replay the same geometry after blending the glass. Only the depth attachment is writable.
@fragment
fn fs_depth() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0);
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
    let t = u.time_fog_grid.x;
    let cam = u.camera_pos.xyz;
    let dist = distance(in.world, cam);

    // Vertical band count for this face: constant-texel-density slices. Only the sides get
    // banded; the top face is one fixed-size band of its own panel.
    let bands = select(1u, max(1u, u32(round(in.height / BAND_UNITS))), in.face != 4u);
    // Band index: 0 at the tower top .. bands-1 at the floor (uv.y = 0 top ..= 1 bottom).
    let bf = in.uv.y * f32(bands);
    let band = u32(min(floor(bf), f32(bands - 1u)));

    // Texture LOD for the atlas sample, derived from the screen-space footprint of the face
    // UVs. Derivative builtins must sit in uniform control flow, so they are evaluated here at
    // the top level (before the far-face early-out below) and the result is used later. A side
    // band maps the full 768-row panel over 1/bands of the face, hence the vertical scale.
    let duv_dx = dpdx(in.uv);
    let duv_dy = dpdy(in.uv);
    let v_scale = select(256.0, f32(bands) * 768.0, in.face != 4u);
    let texel_dx = max(abs(duv_dx.x), abs(duv_dy.x)) * 256.0;
    let texel_dy = max(abs(duv_dx.y), abs(duv_dy.y)) * v_scale;
    // -0.5 LOD bias: the standard sharpening knob. Mid-distance faces land on mip 1-2 purely
    // from dense text minification, which reads as soft even though it removes the aliasing;
    // biasing toward the sharper level keeps the mosaic punchy up close while distant faces
    // still filter down (the bias is a fraction of a level, not a mip disable).
    let lod = log2(max(max(texel_dx, texel_dy), 1.0)) - 0.5;

    // Per-tower siege blend: both palettes are in the uniform and this tower picks its own point
    // along NORMAL -> SIEGE (body, text and highlight together).
    let st = clamp(in.siege_t, 0.0, 1.0);
    let body = mix(u.tower_body_normal, u.tower_body_siege, st);
    let text_col = mix(u.tower_text_normal.rgb, u.tower_text_siege.rgb, st);
    let hl_col = mix(u.highlight_normal.rgb, u.highlight_siege.rgb, st);

    // These boxes are double-sided. A dim image through the rear pane gives the glass
    // depth without letting several rows of reversed text overpower the near face.
    let normals = array<vec3<f32>, 5>(
        vec3<f32>(1.0, 0.0, 0.0), vec3<f32>(-1.0, 0.0, 0.0),
        vec3<f32>(0.0, 0.0, 1.0), vec3<f32>(0.0, 0.0, -1.0),
        vec3<f32>(0.0, 1.0, 0.0));
    let facing = dot(normals[in.face], normalize(cam - in.world));
    let front = facing > 0.0;
    let roof = in.face == 4u;
    let vgrad = clamp(in.world.y / max(in.height, 1.0), 0.0, 1.0);
    let glass = mix(1.0, TOP_ALPHA, smoothstep(0.0, 1.0, vgrad));
    let fog = 1.0 - smoothstep(u.time_fog_grid.y, u.time_fog_grid.z, dist);
    let transmission = exp(-dist / 116.0);
    let alpha = body.a * glass * 1.45 * fog;
    // Premultiply haze by opacity as well as fog. A transparent distant face must add
    // no light at the cull plane, even when dozens overlap at the vanishing point.
    let haze = u.haze.rgb * alpha * (1.0 - transmission) * 0.19;
    if (dist > FAR_TEXT_CUTOFF) {
        return vec4<f32>(haze, alpha);
    }

    // Keep the polished lid luminous by shifting its glow toward blue.
    let base_light = exp(-GLOW_FALLOFF * vgrad);
    let glow = GLOW_TOP + GLOW_BASE * base_light;
    let edge_light = 1.0 - abs(facing);
    let tint = select(body.rgb, text_col * vec3<f32>(0.8, 1.0, 1.42), roof);
    var col = tint * body.a * glow * (1.0 + edge_light * 0.7);
    col += text_col * vec3<f32>(0.10, 0.25, 0.25) * base_light * base_light;

    // Measure the rim in world units, including both axes of the square lid.
    let du = min(in.uv.x, 1.0 - in.uv.x) * (2.0 * TOWER_W);
    let dv = min(in.uv.y, 1.0 - in.uv.y) * select(in.height, 2.0 * TOWER_W, roof);
    let edge = min(du, dv);
    let rim = 1.0 - smoothstep(0.0, 0.18, edge);
    col += text_col * (0.12 + 0.19 * edge_light) * rim;
    let suv = vec2<f32>(in.uv.x, select(bf - f32(band), in.uv.y / 3.0, roof));

    // Which panel does this face show? Sides offset by the band so every band of a tall face
    // carries different text (no vertical repetition); the top face keeps its own layer.
    var panel: u32;
    if (in.face == 4u) {
        panel = in.top_layer;
    } else {
        panel = (in.face_layers[in.face] + band * BAND_STEP) % PANELS;
    }

    // Read the block metadata from the band's own layer (variant A; G/B/A planes are identical
    // across variants). textureLoad for a 2D array takes (coords, array_index, level) -- the
    // use level 0 for exact block ids even when the glyphs are minified.
    let icoord = vec2<i32>(
        min(i32(floor(suv.x * 256.0)), ATLAS_W - 1),
        min(i32(floor(suv.y * 768.0)), ATLAS_H - 1),
    );
    let base = textureLoad(atlas_tex, icoord, i32(panel), 0);
    let b255 = base.b * 255.0;
    let bid = u32(min(b255 + 0.5, 255.0));
    let ph = hash1(b255 + in.anim_phase);
    let period = 6.0 + 14.0 * hash2(b255 + 1.7, in.anim_phase + 3.1);
    let cyc = floor(t / period + ph);
    let cyc_start = (cyc - ph) * period;

    // Top-down redraw wipe: block becomes visible from its top edge downward. Blocks in
    // different bands use different panel ids, so their phases are unrelated: a tall tower's
    // text never redraws in lockstep.
    var visible = step(base.g, (t - cyc_start) / 0.35);
    // Sweeping highlight bar on some blocks, one pass every 2 s per cycle.
    if (hash2(b255 + 5.9, cyc + 11.3) < 0.35) {
        let sweep = fract((t - cyc_start) / 2.0);
        if (abs(base.g - sweep) < 0.04) {
            visible = visible * 2.5;
        }
    }

    // Effective layer flips A/B every cycle (parity of the cycle counter).
    let parity = u32(cyc) & 1u;
    let layer = panel + 32u * parity;

    // One explicit-LOD sample after the layer is fully resolved (non-uniform layer index).
    // `lod` comes from the uniform-flow footprint calculation at the top of this function.
    let samp = textureSampleLevel(atlas_tex, atlas_smp, suv, i32(layer), lod);
    // Independent print densities break up the uniform glow of the atlas, particularly
    // where an inverse-video panel fills a whole row. Directory lettering stays bright.
    let density = hash2(b255 + f32(panel), in.anim_phase + 1.3);
    let ink = select(0.16 + 0.86 * density * density, 1.0, panel >= 28u);
    // Every mosaic starts with a full-width inverse strip. Keep this broad area quieter
    // than the fine lettering below it.
    let strip = select(1.0, 0.35, bid == 1u && panel < 28u);
    let glyph = samp.r * visible * ink * strip;
    let print_tint = text_col * vec3<f32>(1.0, 0.92, 1.0);
    col += print_tint * glyph * select(0.20, 1.0, front);

    // Selected-block highlight: glyph pixels blend toward the highlight color and the whole
    // block gets a translucent fill.
    if (bid == in.highlight_block && bid > 0u) {
        let glyph_mask = smoothstep(0.001, 0.06, samp.r);
        col = mix(col, hl_col, in.highlight_t * glyph_mask);
        col += hl_col * samp.a * 0.5 * in.highlight_t;
    }

    // A failing panel briefly loses light before coming back in the attack colour.
    // Both endpoints are unchanged and the dip is driven by the tower's own clock.
    let power = 1.0 - 0.78 * (4.0 * st * (1.0 - st));
    let emission = col * power * transmission * fog;
    return vec4<f32>(emission + haze, alpha);
}
