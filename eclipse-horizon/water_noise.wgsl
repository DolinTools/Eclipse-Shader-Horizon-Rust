// Eclipse's waterBump.glsl uses the blue channel of the same noise atlas as
// the clouds. Sample these bands identically for normals and refracted light.
const WATER_SCATTER = vec3<f32>(0.60, 0.39, 0.39) * (0.1 / 3.14);

fn water_history_available() -> bool {
    return temporal_aa && frame.reset_reasons == 0u && frame.delta_time > 0.0 && frame.delta_time <= 0.16;
}

fn water_noise(uv: vec2<f32>) -> f32 {
    return textureSampleLevel(cloud_noise, cloud_noise_sampler, uv, 0.0).b;
}

fn water_patchiness(position: vec2<f32>) -> f32 {
    let large = water_noise(position / 600.0);
    return pow(1.0 - pow(1.0 - large, 2.5), 4.5);
}

fn water_rotate_wave(position: vec2<f32>) -> vec2<f32> {
    // Clockwise rotation by 2.39996 radians in Eclipse's tangent plane.
    return -0.737366696 * position + vec2<f32>(0.675492676, -0.675492676) * position.yx;
}

fn water_bands(position: vec2<f32>, patchiness: f32) -> vec3<f32> {
    let motion = frame.time * 0.035 + 0.5 * patchiness;
    let first = water_rotate_wave(position);
    let second = water_rotate_wave(first);
    let third = water_rotate_wave(second);
    return vec3<f32>(
        water_noise(first / vec2<f32>(48.0, 12.0) + motion),
        water_noise(second / vec2<f32>(12.0, 48.0) + motion),
        water_noise(third / 32.0 + motion));
}

fn water_caustic_sample(position: vec2<f32>, extent: f32) -> f32 {
    let patchiness = water_patchiness(position);
    // Mean of the three bands on Eclipse's noise atlas, conditioned on the
    // slow patchiness field. A long volume step crosses many small ridges.
    let average = 1.115 - 0.34 * patchiness;
    if extent >= 3.2 {
        return average;
    }
    let bands = water_bands(position, patchiness);
    let ridges = abs(abs(bands * 2.0 - 1.0) * 2.0 - 1.0);
    let focus = pow(ridges, vec3<f32>(1.0 + patchiness));
    let mean = dot(focus, vec3<f32>(1.0 / 3.0));
    let value = exp((1.0 + 5.0 * sqrt(patchiness)) * (mean - 0.5));
    let detail = (1.0 - smoothstep(1.5, 3.2, extent)) * inverseSqrt(1.0 + 1.8 * extent * extent);
    return mix(average, value, detail);
}

fn water_caustic_focus(world: vec3<f32>, direction: vec3<f32>, depth: f32) -> f32 {
    let position = world.xz + direction.xz * (depth / max(abs(direction.y), 0.035));
    return water_caustic_sample(position, 0.0);
}

fn water_ambient_depth(vertical: f32) -> f32 {
    let x = 1.0 - saturate(vertical);
    let falloff = 1.0 - x * x;
    return 15.0 * falloff * falloff;
}
