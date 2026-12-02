fn compute(input: ComputeInput) {
    if !input.in_bounds {
        return;
    }
    let cell = vec2<i32>(0);
    let history = textureLoad(lightning_state_previous, cell, 0);
    if frame.dimension == 1 {
        // The End has its own shader-driven flashes, separate from vanilla lightning.
        if history.a != 0.375 {
            textureStore(lightning_state, cell, vec4<f32>(0.0, 0.5, hash21(frame.camera_position.xz), 0.375));
            return;
        }
        let dt = frame.delta_time;
        var timer = history.g - dt;
        var seed = history.b;
        var pulse = 0.0;
        if timer <= 0.0 {
            let event = vec2<f32>(f32(frame.frame_index % 65521u), seed * 401.0);
            let wait = hash21(event);
            timer = wait * wait * wait * wait * wait * 5.0;
            seed = hash21(event + 17.62);
            pulse = 1.0;
        }
        let glow = mix(history.r, pulse, saturate(4.0 * dt));
        textureStore(lightning_state, cell, vec4<f32>(glow, timer, seed, 0.375));
        return;
    }
    // Frame sky_color is decoded by Horizon. Its flash is applied before that decode.
    let sky = pow(max(frame.sky_color, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.2));
    if frame.dimension != 0 || history.a < 0.1 || history.a == 0.375 {
        textureStore(lightning_state, cell, vec4<f32>(sky, 0.25));
        return;
    }

    // ClientLevel changes the sky by exactly 22% of the distance to this RGB
    // during a flash. Comparing that signature across frames avoids triggering
    // on every thunderstorm or assuming a position for the lightning bolt.
    let flash_tint = vec3<f32>(0.8, 0.8, 1.0);
    let expected = 0.22 * (flash_tint - history.rgb);
    let residual = length((sky - history.rgb) - expected);
    let was_flashing = history.a > 0.5;
    let tolerance = select(0.0105, 0.043, was_flashing);
    if length(expected) > 0.031 && residual < tolerance {
        let inferred_base = clamp((sky - 0.22 * flash_tint) / 0.78, vec3<f32>(0.0), vec3<f32>(1.0));
        let base = mix(history.rgb, inferred_base, select(0.0, 0.31, was_flashing));
        textureStore(lightning_state, cell, vec4<f32>(base, 1.0));
    } else {
        textureStore(lightning_state, cell, vec4<f32>(sky, 0.25));
    }
}
