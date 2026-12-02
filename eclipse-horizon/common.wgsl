override eclipse_mode: u32 = 0u;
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
override purkinje_strength: f32 = 0.58;
override spatial_aa: bool = true;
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
const SUN_RADIUS = 0.009;
const MOON_RADIUS = 0.0105;
const END_LIGHT = vec3<f32>(0.0, 190.0, 0.0);
const WAVE_CELL = 0.25;
const WAVE_SIZE = vec2<i32>(128);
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

fn stars_on_sphere(ray: vec3<f32>) -> vec3<f32> {
    let azimuth = atan2(ray.z, ray.x);
    let elevation = asin(clamp(ray.y, -1.0, 1.0));
    let coords = vec2<f32>(azimuth, elevation) * vec2<f32>(146.0, 106.0);
    let cell = floor(coords);
    let seed = hash21(cell);
    let center = vec2<f32>(hash21(cell + 7.3), hash21(cell + 32.1)) * 0.56 + 0.22;
    let radius = 0.055 + 0.105 * hash21(cell + 12.3);
    let spot = 1.0 - smoothstep(radius * 0.48, radius, length(fract(coords) - center));
    let tint = mix(vec3<f32>(0.55, 0.69, 1.0), vec3<f32>(1.0, 0.76, 0.56), hash21(cell - 2.5));
    return tint * spot * smoothstep(0.966, 1.0, seed) * smoothstep(0.01, 0.28, ray.y);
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

fn eclipse_orbit(mode: u32) -> EclipseOrbit {
    let sun = frame.sun_direction;
    // The native API exposes the eight-day moon phase, but no absolute world day.
    // Move the Moon east through one synodic cycle, crossing the Sun at new moon.
    let orbit_normal = vec3<f32>(0.0, 0.0, 1.0);
    let along = unit(cross(orbit_normal, sun));
    let across = unit(cross(sun, along));
    let phase = (f32(frame.moon_phase) + frame.day_time - 4.25) * (TAU / 8.0);
    let latitude = 0.045 * sin(2.0 * phase);
    var moon = unit(sun * cos(phase) + along * sin(phase) + across * latitude);
    if mode != 0u && sun.y > 0.06 {
        let offset = select(0.013, 0.00035, mode == 1u);
        moon = unit(sun + along * offset);
    }
    let sep = length(sun - moon);
    let visible = smoothstep(0.0, 0.06, sun.y);
    let covered = 1.0 - smoothstep(MOON_RADIUS - SUN_RADIUS, MOON_RADIUS + SUN_RADIUS, sep);
    let near_alignment = 0.24 * (1.0 - smoothstep(0.005, 0.080, sep));
    let dimming = max(covered, near_alignment) * visible;
    let totality = (1.0 - smoothstep(0.0015, 0.0045, sep)) * visible;
    return EclipseOrbit(moon, dimming, totality);
}

fn daylight() -> f32 {
    return smoothstep(-0.14, 0.17, frame.sun_direction.y);
}

fn solar_color() -> vec3<f32> {
    let height = smoothstep(0.0, 0.62, frame.sun_direction.y);
    return mix(vec3<f32>(1.0, 0.38, 0.13), vec3<f32>(1.0, 0.87, 0.71), height);
}

fn solar_visibility(orbit: EclipseOrbit) -> f32 {
    return (1.0 - orbit.dimming * 0.984) * (1.0 - frame.rain * 0.87);
}

fn overworld_air(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let sun = frame.sun_direction;
    let height = max(ray.y, 0.0);
    let toward_sun = saturate(dot(ray, sun));
    let twilight = exp(-abs(sun.y) * 9.5);
    let horizon = exp(-height * 5.0);
    let day = daylight();
    let blue = mix(vec3<f32>(0.026, 0.135, 0.39), vec3<f32>(0.25, 0.37, 0.53), horizon);
    let night = mix(vec3<f32>(0.0011, 0.0025, 0.008), vec3<f32>(0.010, 0.015, 0.029), horizon);
    let sunset = vec3<f32>(0.87, 0.23, 0.052) * twilight * horizon * (0.09 + 0.61 * pow(toward_sun, 3.0));
    let glare = solar_color() * pow(toward_sun, 22.0) * (0.22 + twilight * 0.27) * day;
    var air = night * (1.0 - day * 0.7) + (blue * day + sunset + glare) * solar_visibility(orbit);
    air += vec3<f32>(0.15, 0.040, 0.009) * horizon * orbit.totality * 0.26;
    let storm = mix(vec3<f32>(0.008, 0.012, 0.020), vec3<f32>(0.12, 0.145, 0.175), day);
    return mix(air, storm * (0.75 + 0.25 * horizon), frame.rain * 0.83);
}

fn end_air(ray: vec3<f32>) -> vec3<f32> {
    let horizon = exp(-abs(ray.y) * 3.8);
    return vec3<f32>(0.011, 0.0055, 0.025) + vec3<f32>(0.10, 0.037, 0.135) * horizon;
}

fn waves(xz: vec2<f32>, time: f32, footprint: f32) -> vec2<f32> {
    if footprint >= 2.50 {
        return vec2<f32>(0.0);
    }
    let swell = sin(dot(xz, vec2<f32>(0.17, -0.21)) + time * 0.73);
    let a = dot(xz, vec2<f32>(0.91, 0.42)) * 1.25 - time * 1.9 + 1.3 * swell;
    let b = dot(xz, vec2<f32>(-0.57, 0.82)) * 2.53 - time * 2.25 + 0.85 * cos(a);
    let c = dot(xz, vec2<f32>(0.39, -0.92)) * 4.74 - time * 3.05 + 0.62 * sin(b);
    // Keep each wavelength only while it fits into several pixels.
    let resolved = 1.0 - smoothstep(vec3<f32>(1.0, 0.45, 0.21), vec3<f32>(2.50, 1.20, 0.64), vec3<f32>(footprint));
    return 0.063 * cos(a) * vec2<f32>(0.91, 0.42) * resolved.x
         + 0.050 * cos(b) * vec2<f32>(-0.57, 0.82) * resolved.y
         + 0.028 * cos(c) * vec2<f32>(0.39, -0.92) * resolved.z;
}

fn caustic_pattern(world: vec3<f32>) -> f32 {
    let p = world.xz + vec2<f32>(world.y * 0.36, world.y * -0.23);
    let drift = sin(dot(p, vec2<f32>(1.17, -0.89)) + frame.time * 0.95);
    let x = sin(dot(p, vec2<f32>(4.5, 2.3)) + drift * 0.9 - frame.time * 1.7);
    let y = sin(dot(p, vec2<f32>(-2.6, 4.8)) + x * 1.5 + frame.time * 1.31);
    return pow(saturate(1.0 - abs(x + y) * 0.58), 5.0);
}

fn rain_rings(xz: vec2<f32>, time: f32) -> f32 {
    let id = floor(xz);
    let clock = time * 1.7 + hash21(id);
    let age = fract(clock);
    let seed = id + floor(clock) * 7.0;
    let center = vec2<f32>(hash21(seed), hash21(seed + 13.5)) * 0.42 + 0.29;
    let delta = length(fract(xz) - center) - age * 0.29;
    return sin(delta * 195.0) * exp(-abs(delta) * 31.0) * sin(age * PI);
}
