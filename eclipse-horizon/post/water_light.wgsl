fn underwater_visibility(position: vec3<f32>) -> f32 {
    if frame.has_shadow == 0u {
        return 1.0;
    }
    let shadow = shadow_position(position);
    if any(shadow <= vec3<f32>(0.001)) || any(shadow >= vec3<f32>(0.999)) {
        return 1.0;
    }
    return textureSampleCompareLevel(shadow_map, shadow_sampler, shadow.xy, shadow.z);
}

fn post(input: PostInput) -> vec4<f32> {
    if frame.eye_in != 1u || max(frame.blindness, frame.darkness) > 0.1 {
        return vec4<f32>(0.0);
    }
    let path = water_volume_path(input.uv, input.depth);
    let orbit = eclipse_orbit(eclipse_mode);
    let direction = frame.light_direction;
    let sky_light = frame.eye_light_smooth.y;
    let sun = daylight() * solar_visibility(orbit) * solar_color();
    let moon = vec3<f32>(0.078, 0.125, 0.205) * (1.0 - daylight()) * smoothstep(-0.1, 0.35, orbit.moon.y);
    let phase_forward = 0.20 + 0.80 * pow(saturate(dot(path.ray, direction)), 7.0);
    let direct = (sun + moon) * sky_light * phase_forward * 0.92;
    let biome_scattering = mix(vec3<f32>(0.018, 0.034, 0.054), frame.fog_color * 0.22, 0.42);
    let ambient = biome_scattering * (0.15 + 0.85 * sky_light * (0.16 + 0.84 * daylight()))
        + vec3<f32>(0.048, 0.025, 0.009) * frame.eye_light_smooth.x;
    let scatter_ratio = vec3<f32>(0.0191, 0.0124, 0.0124) / WATER_ABSORPTION;
    let jitter = hash21(floor(input.uv * frame.resolution * 0.25));

    // As in Eclipse, use shorter steps near the viewer and integrate extinction
    // analytically over each interval. The pass runs at quarter resolution.
    let ratio = 1.34950372; // 11^(1/8)
    var exponential = 1.0;
    var transmittance = vec3<f32>(1.0);
    var scattered = vec3<f32>(0.0);
    for (var step = 0u; step < 8u; step += 1u) {
        let next = exponential * ratio;
        let start = (exponential - 1.0) * path.distance * 0.1;
        let stop = (next - 1.0) * path.distance * 0.1;
        let position = path.ray * mix(start, stop, jitter);
        let depth_below_surface = max(0.0, path.source_depth - position.y);
        let through_sun = exp(-WATER_ABSORPTION * (depth_below_surface / max(abs(direction.y), 0.12)));
        var illumination = ambient * exp(-WATER_ABSORPTION * (depth_below_surface * 0.24));
        if dot(direct, LUMA) > 0.002 {
            let visibility = underwater_visibility(position);
            let caustic = select(1.0, 0.65 + 0.79 * caustic_pattern(frame.camera_position + position), water_caustics);
            illumination += direct * through_sun * visibility * caustic;
        }
        let segment = exp(-WATER_ABSORPTION * (stop - start));
        scattered += illumination * scatter_ratio * (1.0 - segment) * transmittance;
        transmittance *= segment;
        exponential = next;
    }
    return vec4<f32>(scattered, path.distance / WATER_VOLUME_RANGE);
}
