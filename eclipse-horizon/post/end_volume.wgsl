const END_VORTEX_LIGHT = vec3<f32>(0.0, 200.0, 0.0);
const END_VORTEX_COLOR = vec3<f32>(0.5, 0.4, 1.0);
const END_FLASH_COLOR = vec3<f32>(0.75, 0.5, 1.0);

fn end_storm_density(world: vec3<f32>, footprint: f32) -> f32 {
    let from_center = world - vec3<f32>(0.0, 100.0, 0.0);
    let void_fog = exp2(-sqrt(max(world.y + 60.0, 0.0)));
    let horizontal2 = dot(world.xz, world.xz);
    let vertical = from_center.y * 0.8;
    let radius2 = horizontal2 + vertical * vertical;
    // Inside the island cavity every possible noise value is masked out.
    // Do this before the rotation or light probes, including for the central sky.
    if radius2 <= 76.0 * 76.0 {
        return void_fog;
    }
    let cavity = max(1.0 - sqrt(radius2) / 95.0, 0.0) * 5.0;
    let ring = vec2<f32>(sqrt(horizontal2) - 150.0, vertical);
    let torus = 1.0 - saturate((dot(ring, ring) - 150.0) / 3750.0);
    let vortex = saturate(300.0 - length(world));
    let gain = mix(2.0, 1.0, vortex);
    if cavity + torus >= gain - 0.32 * (1.0 - ECLIPSE_FOG_NOISE_LIMIT) {
        return void_fog;
    }
    var sample_pos = world * vec3<f32>(1.0, 1.0 / 48.0, 1.0);
    let swirl = saturate(sqrt(max(length(from_center) / 200.0 - 1.0, 0.0)));
    if swirl < 1.0 {
        let angle = 2.39996 + sample_pos.y / 1.5 + frame.time / 50.0;
        let s = sin(angle);
        let c = cos(angle);
        let spun = vec2<f32>(sample_pos.x * c - sample_pos.z * s, sample_pos.x * s + sample_pos.z * c);
        let azimuth = mix(spun, sample_pos.xz, swirl);
        sample_pos = vec3<f32>(azimuth.x, sample_pos.y, azimuth.y);
    }
    let body = eclipse_volume_noise(sample_pos * 12.0);
    let mass = exp(-body * mix(10.0, 4.0, vortex)) * gain - cavity - torus;
    if mass <= 0.32 * (1.0 - ECLIPSE_FOG_NOISE_LIMIT) {
        return void_fog;
    }
    // Erosion spans several blocks: the packed field stays correlated across
    // ~16 texels, sampled here at 3.4-3.6 texels per horizontal block.
    let erosion_detail = 1.0 - smoothstep(1.5, 6.5, footprint);
    var erosion = 0.764;
    if erosion_detail > 0.0 {
        let fine = eclipse_volume_noise((sample_pos - frame.time / 18.0) * (124.0 + (1.0 - body) * 7.0));
        erosion = mix(erosion, 1.0 - fine, erosion_detail);
    }
    return max(mass - 0.32 * erosion, 0.0) + void_fog;
}

fn end_light_scatter(distance: f32, density: f32, shadow: f32, light: vec3<f32>) -> vec3<f32> {
    let phase = 100.0 * exp(-distance / 25.0);
    let direct = phase * exp(-7.0 * shadow);
    let indirect = phase * phase * (1.0 - exp(-density * density))
        * (1.0 - exp(-shadow * vec3<f32>(0.6, 2.0, 2.0)));
    return light * 0.25 * (direct + indirect);
}

fn end_storm_light(world: vec3<f32>, density: f32, footprint: f32,
                   flash_source: vec3<f32>, flash: f32) -> vec3<f32> {
    let vortex = saturate(300.0 - length(world));
    if vortex <= 0.0 && flash <= 0.00001 {
        return vec3<f32>(0.0);
    }
    let toward_light = mix(flash_source, END_VORTEX_LIGHT, vortex) - world;
    let distance = length(toward_light);
    if distance > 365.0 {
        return vec3<f32>(0.0);
    }
    // The projected footprint contracts toward the point light.
    var shadow = end_storm_density(world + toward_light * 0.05, footprint * 0.95)
        + end_storm_density(world + toward_light * 0.30, footprint * 0.70);
    if cloud_quality > 0u {
        shadow += end_storm_density(world + toward_light * 0.55, footprint * 0.45);
    }
    let light = mix(END_FLASH_COLOR * flash, END_VORTEX_COLOR, vortex);
    return end_light_scatter(distance, density, shadow, light);
}

fn end_integrate(state: vec4<f32>, distance: f32, width: f32, density: f32,
                 light: vec3<f32>, haze: vec3<f32>) -> vec4<f32> {
    let clearing = saturate(distance / 100.0);
    let extinction = min(density, clearing * clearing);
    let transmission = exp(-extinction * width);
    let ambient = vec3<f32>(0.3, 0.35, 1.0) * (0.002 + 0.018 * exp(-density * density * 50.0));
    let storm = (ambient + light) * (1.0 - transmission);
    let air = haze * ((1.0 - exp(-0.001 * width)) * transmission);
    return vec4<f32>(state.rgb + state.a * (storm + air), state.a * transmission);
}

// The main island is inside a clear ellipsoid. As long as the scaled radius
// is <= 75, even the furthest light probe lies within the empty core:
// 0.45 * 75 + 0.55 * 80 = 77.75, below the first possible storm at 78.16.
fn end_clear_distance(ray: vec3<f32>) -> f32 {
    let axis = vec3<f32>(1.0, 0.8, 1.0);
    let offset = (frame.camera_position - vec3<f32>(0.0, 100.0, 0.0)) * axis;
    let gap = 75.0 * 75.0 - dot(offset, offset);
    if gap <= 0.0 {
        return 0.0;
    }
    let direction = ray * axis;
    let a = dot(direction, direction);
    let b = dot(direction, offset);
    return (sqrt(b * b + a * gap) - b) / a;
}

fn end_volume(input: PostInput) -> vec4<f32> {
    if !clouds_on || frame.eye_in != 0u || frame.blindness >= 0.8 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let ray = unit(view_position(input.uv, 0.001) - view_position(input.uv, 0.5));
    var limit = mix(380.0, 300.0, ray.y * ray.y);
    if input.depth > 0.0 {
        limit = min(limit, length(view_position(input.uv, input.depth)));
    }
    let pixel_cone = 8.0 / max(1.0, frame.resolution.y * abs(frame.projection[1].y));
    let lightning = textureLoad(lightning_state, vec2<i32>(0), 0);
    let seed = lightning.b * 717.0;
    let flash_cell = (floor(frame.camera_position / 200.0) + 0.5) * 200.0;
    let flash_offset = vec3<f32>(hash21(vec2<f32>(seed, 1.0)), hash21(vec2<f32>(seed, 23.0)),
        hash21(vec2<f32>(seed, 131.0))) * 5.0 - 2.5;
    let flash_source = flash_cell + flash_offset;
    let sky_phase = 0.5 + 5.0 * pow(ray.y * 0.5 + 0.5, 4.0);
    let haze_color = vec3<f32>(0.37, 0.32, 0.75) * (sky_phase * 0.05);
    let tint = 1.0 - max(frame.blindness, frame.darkness);

    // Iris accumulates different offsets of the same logarithmic march over
    // time. Integrate a small set of those offsets here, at quarter resolution.
    // Each phase needs its own transmission: averaging densities would fill
    // the bright gaps between the clouds and draw concentric bands overhead.
    let steps = select(10u, 15u, cloud_quality > 0u);
    let log_step = log(11.0) / f32(steps);
    let growth = exp(log_step);
    let scale = limit * 0.1;
    // Share the smooth, analytically bounded part of the march across all
    // phases. A single vector evaluates the void fog and its shadow probes.
    let clear_limit = end_clear_distance(ray);
    let offsets = vec4<f32>(0.0, 0.05, 0.30, 0.55);
    let midpoint = sqrt(growth);
    var start = 1.0;
    var first = 0u;
    var clear = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    for (; first < steps; first += 1u) {
        let next = start * growth;
        if (next - 1.0) * scale > clear_limit {
            break;
        }
        let distance = (start * midpoint - 1.0) * scale;
        let point = frame.camera_position + ray * distance;
        let to_light = END_VORTEX_LIGHT - point;
        let heights = point.y + 60.0 + offsets * to_light.y;
        let fog = exp2(-sqrt(max(heights, vec4<f32>(0.0))));
        let shadow = fog.y + fog.z + select(0.0, fog.w, cloud_quality > 0u);
        let light = end_light_scatter(length(to_light), fog.x, shadow, END_VORTEX_COLOR);
        clear = end_integrate(clear, distance, (next - start) * scale, fog.x, light, haze_color);
        start = next;
    }
    if first == steps {
        return vec4<f32>(clear.rgb * tint, clear.a);
    }

    let spread = smoothstep(64.0, 122.0, limit);
    let phases = select(1u, select(5u, 8u, cloud_quality == 2u), cloud_quality > 0u && spread > 0.0);
    var result = vec4<f32>(0.0);
    for (var phase = 0u; phase < phases; phase += 1u) {
        let offset = mix(0.5, (f32(phase) + 0.5) / f32(phases), spread);
        var segment = start * exp(log_step * offset);
        var state = clear;
        for (var i = first; i < steps; i += 1u) {
            let distance = (segment - 1.0) * scale;
            let point = frame.camera_position + ray * distance;
            let footprint = distance * pixel_cone;
            let density = end_storm_density(point, footprint);
            let light = end_storm_light(point, density, footprint, flash_source, lightning.r);
            state = end_integrate(state, distance, segment * log_step * scale, density, light, haze_color);
            if state.a < 0.00001 {
                break;
            }
            segment *= growth;
        }
        result += state;
    }
    return vec4<f32>(result.rgb * tint, result.a) / f32(phases);
}
