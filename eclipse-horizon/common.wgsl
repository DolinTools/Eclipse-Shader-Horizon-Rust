override eclipse_mode: u32 = 0u;
override iris_sun_path: bool = true;
override clouds_on: bool = true;
override cloud_quality: u32 = 1u;
override aurora_on: bool = true;
override rainbow_on: bool = true;
override soft_shadows: bool = true;
override shadow_detail: u32 = 1u;
override shadow_range: u32 = 1u;
override color_shadows: bool = true;
override water_caustics: bool = true;
override water_mirror: bool = true;
override water_wave_strength: f32 = 1.0;
override water_simulation: bool = true;
override water_dispersion: f32 = 1.0;
override water_smudge: f32 = 0.0;
override water_large_waves: bool = false;
override wind_on: bool = true;
override snow_overlay: bool = true;
override glowing_ores: bool = true;
override shafts_strength: f32 = 0.65;
override bloom_strength: f32 = 0.30;
override exposure: f32 = 1.0;
override ambient_strength: f32 = 0.82;
override ambient_detail: u32 = 1u;
override bounce_strength: f32 = 0.24;
override screen_contact: bool = true;
override eye_adaptation: bool = true;
override purkinje_strength: f32 = 1.0;
override spatial_aa: bool = true;
override temporal_aa: bool = true;
override sharpen_amount: f32 = 0.34;
override aperture: f32 = 0.0;
override focus_distance: f32 = 0.0;
override bokeh_wide: f32 = 1.0;
override shutter_amount: f32 = 0.0;
override chromatic_amount: f32 = 0.0;
override nether_heat: bool = true;
override wet_lens: bool = true;
override dust_storms: bool = true;
override snow_storms: bool = true;
override camera_torch: bool = false;
override torch_reach: f32 = 32.0;
override film_grain: f32 = 0.0;
override lens_vignette: f32 = 0.0;
override color_saturation: f32 = 1.0;
override highlight_crosstalk: f32 = 0.0;
override white_temperature: u32 = 3u;
override tone_curve: u32 = 0u;

const PI = 3.14159265;
const TAU = 6.28318531;
const UP = vec3<f32>(0.0, 1.0, 0.0);
const LUMA = vec3<f32>(0.2126, 0.7152, 0.0722);
const END_LIGHT = vec3<f32>(0.0, 190.0, 0.0);
const WAVE_CELL = 0.125;
const WAVE_SIZE = vec2<i32>(256);
const WATER_ABSORPTION = vec3<f32>(0.392389, 0.108329, 0.0660636);

fn wave_anchor(camera: vec2<f32>) -> vec2<f32> {
    return floor(camera / WAVE_CELL) * WAVE_CELL;
}

fn saturate(x: f32) -> f32 {
    return clamp(x, 0.0, 1.0);
}

fn unit(v: vec3<f32>) -> vec3<f32> {
    return v * inverseSqrt(max(dot(v, v), 1e-10));
}

fn hash21(p: vec2<f32>) -> f32 {
    var q = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

fn star_intensity(cell: vec3<f32>) -> f32 {
    var q = fract(cell * 0.1031);
    q += dot(q, q.zyx + 31.32);
    return saturate(fract((q.x + q.y) * q.z) * 100.0 - 99.0);
}

fn eclipse_stars(ray: vec3<f32>) -> f32 {
    // Eclipse's default stable star field, after Shadertoy Md2SR3.
    let p = ray * 300.0;
    let cell = floor(p);
    let f = fract(p.xy);
    let a = star_intensity(cell);
    let b = star_intensity(cell + vec3<f32>(1.0, 0.0, 0.0));
    let c = star_intensity(cell + vec3<f32>(0.0, 1.0, 0.0));
    let d = star_intensity(cell + vec3<f32>(1.0, 1.0, 0.0));
    let intensity = mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    return exp(20.0 * (intensity - 1.0));
}

fn tangent_to(d: vec3<f32>) -> vec3<f32> {
    let axis = select(UP, vec3<f32>(0.0, 0.0, 1.0), abs(d.y) > 0.98);
    return unit(cross(axis, d));
}

struct EclipseOrbit {
    moon: vec3<f32>,
    dimming: f32,
    totality: f32,
}

fn fog_phase(cosine: f32) -> f32 {
    // Eclipse's forward phase combines a narrow peak and a broad scattering tail.
    let angle = clamp(0.5 - 0.5 * cosine, 0.001, 1.0);
    return 5.0 * (1.5 * exp2(-15.0 * pow(angle, 0.3)) + exp2(-6.25 * sqrt(angle)));
}

fn eclipse_sun_direction() -> vec3<f32> {
    let s = frame.sun_direction;
    // Iris sunPathRotation = -35 degrees rotates the noon sun towards +Z.
    return select(s, vec3<f32>(s.x, s.y * 0.819152044, s.y * 0.573576436), iris_sun_path);
}

fn eclipse_orbit(mode: u32) -> EclipseOrbit {
    let sun = eclipse_sun_direction();
    // begin.csh uses eight-day months and a 96-day inclination cycle. The
    // native frame has a lunar phase but no world day. Keep the first
    // month's full moon and the third month's eclipse, with a continuous
    // transition between the two as the moon waxes and wanes.
    let days = f32(frame.moon_phase) + frame.day_time - 2.0;
    let hour_angle = (days - 1000.0 / 24000.0) * (1.125 * TAU) - PI;
    let phase_distance = abs(days - 2.0);
    let new_moon = 1.0 - smoothstep(0.5, 3.0, phase_distance);
    let first_month = smoothstep(0.0, 48.0, abs(days));
    let eclipse_month = smoothstep(0.0, 48.0, days + 16.0);
    // Match the period at the boundary of the eight phases.
    let first_orbit = mix(first_month, smoothstep(0.0, 48.0, abs(days - 8.0)),
                          smoothstep(2.0, 5.0, days));
    let declination = 0.244346095 * (2.0 * mix(first_orbit, eclipse_month, new_moon) - 1.0);
    let sin_d = sin(declination);
    let cos_d = cos(declination);
    let projected = cos_d * cos(hour_angle);
    var moon = vec3<f32>(-cos_d * sin(hour_angle),
        -0.64278761 * sin_d + 0.76604444 * projected,
         0.76604444 * sin_d + 0.64278761 * projected);
    if !iris_sun_path {
        moon = vec3<f32>(moon.x, 0.819152044 * moon.y + 0.573576436 * moon.z,
                       -0.573576436 * moon.y + 0.819152044 * moon.z);
    }
    if mode != 0u && sun.y > 0.06 {
        let offset = select(0.029, 0.00035, mode == 1u);
        moon = unit(sun + tangent_to(sun) * offset);
    }
    let sep = length(sun - moon);
    let visible = smoothstep(0.0, 0.06, sun.y);
    let dimming = (1.0 - smoothstep(0.005, 0.09, sep)) * visible;
    let totality = (1.0 - smoothstep(0.002, 0.008, sep)) * visible;
    return EclipseOrbit(moon, dimming, totality);
}

fn daylight() -> f32 {
    return smoothstep(-0.14, 0.17, eclipse_sun_direction().y);
}

fn solar_color() -> vec3<f32> {
    let height = smoothstep(0.0, 0.62, eclipse_sun_direction().y);
    return mix(vec3<f32>(1.0, 0.38, 0.13), vec3<f32>(1.0, 0.87, 0.71), height);
}

fn solar_visibility(orbit: EclipseOrbit) -> f32 {
    // Cloud optical depth and wet-air extinction already respond to rain.
    // Dimming the emitter as well turns a warm overcast into a blue night.
    return 1.0 - orbit.dimming;
}

fn end_air(ray: vec3<f32>) -> vec3<f32> {
    // The End's visible color is integrated by the volume pass.
    return vec3<f32>(0.00006, 0.00005, 0.00010) * (1.0 - 0.2 * abs(ray.y));
}
