// Additive lane beams. The geometry follows the street in world space. Shade the
// distance from each view ray to the segment so its round core also shows end-on.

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

const RADIUS: f32 = 1.5; // bounds the halo in world units
const CORE_SIGMA: f32 = 0.14; // hot core radius (world units)
const GLOW_SIGMA: f32 = 0.55; // colored halo radius (world units)

struct VsIn {
    @location(0) corner: vec3<f32>,
    @location(2) inst_pos: vec3<f32>,
    @location(3) inst_len: f32,
    @location(4) inst_dir: vec3<f32>,
    @location(5) inst_intensity: f32,
    @location(6) inst_color: vec3<f32>,
}
struct VsOut {
    @builtin(position) clip: vec4<f32>,
    @location(0) world: vec3<f32>,
    @location(1) @interpolate(flat) head: vec3<f32>,
    @location(2) @interpolate(flat) dir: vec3<f32>,
    @location(3) @interpolate(flat) color: vec3<f32>,
    @location(4) @interpolate(flat) intensity: f32,
    @location(5) @interpolate(flat) len: f32,
}

@vertex
fn vs_main(in: VsIn) -> VsOut {
    let dir = normalize(in.inst_dir);
    let up = vec3<f32>(0.0, 1.0, 0.0);
    let side = cross(up, dir); // lanes run along X or Z
    let along = mix(-in.inst_len - RADIUS, RADIUS, in.corner.z);
    let p = in.inst_pos + along * dir + RADIUS * (side * in.corner.x + up * in.corner.y);
    var out: VsOut;
    out.clip = u.view_proj * vec4<f32>(p, 1.0);
    out.world = p;
    out.head = in.inst_pos;
    out.dir = dir;
    out.color = in.inst_color;
    out.intensity = in.inst_intensity;
    out.len = in.inst_len;
    return out;
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
    let cam = u.camera_pos.xyz;
    let ray = normalize(in.world - cam);
    // Project the head and travel axis onto the plane perpendicular to the ray.
    // Clamp to the finite segment, choosing the bright head when viewed exactly end-on.
    let head = in.head - cam;
    let offset = head - ray * dot(head, ray);
    let axis = in.dir - ray * dot(in.dir, ray);
    let behind = clamp(dot(offset, axis) / max(dot(axis, axis), 1e-6), 0.0, in.len);
    let radial = offset - axis * behind;
    let r2 = dot(radial, radial);
    let core = exp(-r2 / (2.0 * CORE_SIGMA * CORE_SIGMA));
    let halo = exp(-r2 / (2.0 * GLOW_SIGMA * GLOW_SIGMA));
    let env = exp(-behind / max(0.35 * in.len, 2.0));

    // Ease close passes out before the near plane can fill the view with glow.
    let dist = distance(in.world, cam);
    let fog = smoothstep(1.0, 7.0, dist) * (1.0 - smoothstep(u.time_fog_grid.y, u.time_fog_grid.z, dist));

    // Luminance of the beam color; the hot core lifts toward near-white while the halo keeps
    // the saturated hue so the beam's color stays unmistakable (green dominates red/blue).
    let lum = dot(max(in.color, vec3<f32>(0.0)), vec3<f32>(0.2126, 0.7152, 0.0722));
    let hot = in.color * 1.6 + vec3<f32>(0.35 * lum); // near-white head core
    let body = mix(in.color * 0.55, hot, core); // core replaces the halo at the axis
    let c = body * (0.25 * halo + 0.95 * core) * env * in.intensity * fog;
    return vec4<f32>(c, 1.0);
}
