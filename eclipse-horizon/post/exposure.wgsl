var<workgroup> luminance_sum: array<vec3<f32>, 64>;

fn dawn_glare_meter() -> f32 {
    if frame.eye_in != 0u || frame.blindness > 0.0 || frame.darkness > 0.0 {
        return 1.0;
    }
    let sun = frame.sun_direction;
    let low_sun = smoothstep(0.020, 0.12, sun.y) * (1.0 - smoothstep(0.27, 0.45, sun.y));
    let into_sun = smoothstep(0.78, 0.965, dot(-frame.view_inverse[2].xyz, sun));
    let open_sky = smoothstep(0.36, 0.78, frame.eye_light_smooth.y);
    let sunlight = solar_visibility(eclipse_orbit(eclipse_mode));
    // Iris meters the composited atmosphere and broad lens glow. This compute
    // pass runs earlier, so include their forward energy in backlit open air.
    return 1.0 + 0.88 * low_sun * into_sun * open_sky * sunlight;
}

fn compute(input: ComputeInput) {
    let i = input.local;
    // Eclipse meters the central 70% of a softened image and uses a separate
    // blue-weighted luminance for rod adaptation. Three nearby reads approximate
    // the original bloom mip without another fullscreen pass.
    let grid = (vec2<f32>(input.cell.xy) + 0.5) / 8.0;
    let uv = select(grid, vec2<f32>(0.5) + (grid - 0.5) * 0.70, frame.dimension == 0);
    var color = textureSampleLevel(scene_color, linear_sampler, uv, 0.0).rgb;
    if frame.dimension == 0 {
        let sample_axis = vec2<f32>(0.012, select(-0.018, 0.018, (i & 1u) == 0u));
        let before = textureSampleLevel(scene_color, linear_sampler, uv - sample_axis, 0.0).rgb;
        let after = textureSampleLevel(scene_color, linear_sampler, uv + sample_axis, 0.0).rgb;
        color = (2.0 * color + before + after) * 0.25;
    }
    let centre = 1.0 - 0.54 * saturate(length((uv - 0.5) * 1.42));
    let average_luma = log2(clamp(dot(color, LUMA), 0.0003, 6.0));
    let blue_luma = log2(clamp(dot(color, vec3<f32>(0.07, 0.22, 0.71)), 0.0001, 0.08));
    luminance_sum[i] = vec3<f32>(average_luma * centre, blue_luma * centre, centre);
    workgroupBarrier();
    for (var stride = 32u; stride > 0u; stride /= 2u) {
        if i < stride {
            luminance_sum[i] += luminance_sum[i + stride];
        }
        workgroupBarrier();
    }
    if i == 0u && input.in_bounds {
        let metered = exp2(luminance_sum[0].xy / luminance_sum[0].z);
        var desired_exposure = clamp(pow(0.15 / metered.x, 0.34), 0.68, 1.46);
        var rods = 1.0 - smoothstep(0.010, 0.13, metered.x);
        if frame.dimension == 0 {
            let perceived_luma = metered.x * dawn_glare_meter();
            desired_exposure = clamp(0.35 / log(1.05 + sqrt(perceived_luma)), 0.62, 1.54);
            let sensitivity = max(0.012 / log2(metered.y + 1.002) - 0.1, 0.0) * 1.2;
            rods = saturate(desired_exposure * desired_exposure * sensitivity / (1.0 + sensitivity));
        }
        let center = vec2<f32>(0.5);
        let depth = depth_at(center);
        let focus = select(92.0, clamp(length(view_position(center, max(depth, 0.00002))), 0.56, 92.0), depth > 0.0);
        let old = textureLoad(exposure_state_previous, vec2<i32>(0), 0);
        var state = vec3<f32>(desired_exposure, rods, focus);
        if old.w > 0.0 && frame.reset_reasons == 0u && frame.delta_time > 0.0 {
            let exposure_rate = select(1.52, 3.9, desired_exposure < old.x);
            let rate = vec3<f32>(exposure_rate, 2.3, 4.1);
            state = mix(old.xyz, state, 1.0 - exp(-rate * min(frame.delta_time, 0.10)));
        }
        let adapted = select(1.0, state.x, eye_adaptation);
        textureStore(exposure_state, vec2<i32>(0), vec4<f32>(adapted, state.yz, 1.0));
    }
}
