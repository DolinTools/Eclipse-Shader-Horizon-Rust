fn underwater_visibility(position: vec3<f32>) -> vec3<f32> {
    if frame.has_shadow == 0u {
        return vec3<f32>(1.0);
    }
    let shadow = shadow_position(position);
    if any(shadow <= vec3<f32>(0.001)) || any(shadow >= vec3<f32>(0.999)) {
        return vec3<f32>(1.0);
    }
    let solid = textureSampleCompareLevel(shadow_map, shadow_sampler, shadow.xy, shadow.z);
    if color_shadows && solid > 0.02 {
        let size = vec2<i32>(textureDimensions(shadow_color));
        let pixel = clamp(vec2<i32>(shadow.xy * vec2<f32>(size)), vec2<i32>(0), size - 1);
        let pane = textureLoad(shadow_color, pixel, 0);
        // The nearest translucent shadow is usually the water surface. Only
        // tint shafts through glass, never through the water a second time.
        if pane.a > 0.005 && pane.a < 0.995 {
            let clear = textureSampleCompareLevel(shadow_map_translucent, shadow_sampler, shadow.xy, shadow.z);
            return mix(vec3<f32>(1.0), unit(pane.rgb + 0.0001), (1.0 - clear) * pane.a) * solid;
        }
    }
    return vec3<f32>(solid);
}

fn post(input: PostInput) -> vec4<f32> {
    if frame.eye_in != 1u || max(frame.blindness, frame.darkness) > 0.1 {
        return vec4<f32>(0.0);
    }
    let path = water_volume_path(input.uv, input.depth);
    let distance = min(path.distance, WATER_VOLUME_RANGE);
    let orbit = eclipse_orbit(eclipse_mode);
    let sun_direction = eclipse_sun_direction();
    let direction = select(orbit.moon, sun_direction, sun_direction.y > 0.0);
    let sky_light = frame.eye_light_smooth.y;
    let day = daylight();
    // The Eclipse integral receives the full sky irradiance and attenuates
    // it with the water column. Only fade that source out in enclosed pools.
    let open_water = smoothstep(0.0, 0.40, sky_light);
    var ambient = textureLoad(lightning_state, vec2<i32>(1, 0), 0).rgb * (0.75 * (0.04 + 0.96 * open_water));
    ambient += vec3<f32>(0.048, 0.025, 0.009) * frame.eye_light_smooth.x + 0.02 * frame.night_vision;
    var direct = vec3<f32>(0.0);
    let phase = fog_phase(dot(path.ray, direction));
    if frame.dimension == 0 && sky_light > 0.01 {
        let source = textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb;
        let sun = source * smoothstep(0.0, 0.075, sun_direction.y) * solar_visibility(orbit);
        let moon = vec3<f32>(0.763586, 0.816379, 1.0) * 0.009375 * (1.0 - day) * smoothstep(-0.10, 0.35, orbit.moon.y)
            * eclipse_moon_phase(orbit) * (1.0 - 0.85 * frame.rain);
        let surface = frame.camera_position + vec3<f32>(0.0, path.source_depth, 0.0);
        let mask = cloud_sun_transmission(surface, direction);
        direct = (sun + moon) * open_water * mask * phase;
        if textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5 {
            ambient += vec3<f32>(1.3, 1.5, 3.0) * sky_light;
        }
    }
    let ambient_path = water_ambient_depth(0.333 - path.ray.y);
    let scatter_ratio = WATER_SCATTER / WATER_ABSORPTION;
    let has_direct = dot(direct, LUMA) > 0.002;
    // Eclipse stores blue noise in the alpha channel. Freeze the seed when
    // no temporal history is available, including the first frame of a view.
    let cell = vec2<i32>(input.uv * frame.resolution * 0.25);
    let blue = textureLoad(cloud_noise, cell % vec2<i32>(512), 0).a;
    let temporal = water_history_available();
    let noise = select(blue, fract(blue + f32(frame.frame_index % 256u) * 0.618033989), temporal);
    let jitter_scale = select(0.46, 0.88, temporal);
    let inv_elevation = 1.0 / max(abs(direction.y), 0.035);
    let to_surface = direction.xz * inv_elevation;
    let projection = path.ray.xz - path.ray.y * to_surface;
    let start_xz = frame.camera_position.xz + path.source_depth * to_surface;
    let step_stretch = length(projection);
    let ambient_source = ambient * exp(-WATER_ABSORPTION * ambient_path);

    // Eclipse uses eight exponential steps. Integrate each interval exactly
    // and keep the shadow jitter spatially stable without a temporal buffer.
    let ratio = 1.34950372; // 11^(1/8)
    var exponential = 1.0;
    var transmittance = vec3<f32>(1.0);
    var scattered = vec3<f32>(0.0);
    for (var step = 0u; step < 8u; step += 1u) {
        let next = exponential * ratio;
        let start = (exponential - 1.0) * distance * 0.1;
        let stop = (next - 1.0) * distance * 0.1;
        let offset = fract(noise + f32(step) * 0.618033989);
        let fraction = select(0.475, 0.475 + (offset - 0.5) * jitter_scale, has_direct);
        let progress = mix(start, stop, fraction);
        let position = path.ray * progress;
        let depth = max(0.0, path.source_depth - position.y);
        var illumination = ambient_source * exp(-WATER_ABSORPTION * depth);
        if has_direct {
            let visibility = underwater_visibility(position);
            let through_sun = exp(-WATER_ABSORPTION * (depth * inv_elevation));
            var focus = 1.0;
            if water_caustics && dot(visibility * through_sun, LUMA) > 0.002 {
                let bubble = exp2(-10.0 * saturate(1.0 - progress / 16.0));
                let surface_xz = start_xz + progress * projection;
                let caustic = water_caustic_sample(surface_xz, (stop - start) * step_stretch);
                focus = max(mix(0.5, 1.5, bubble) * max(caustic, phase * 0.5), phase);
            }
            illumination += direct * through_sun * visibility * focus;
        }
        let segment = exp(-WATER_ABSORPTION * (stop - start));
        scattered += illumination * scatter_ratio * (1.0 - segment) * transmittance;
        transmittance *= segment;
        exponential = next;
    }
    return vec4<f32>(scattered, 1.0);
}
