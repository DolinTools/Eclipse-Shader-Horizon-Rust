// Use the unused last column of the bloom atlas for the camera. The bottom
// texel carries L, blue response and focus. The one above carries gain, rod
// contribution and focus. This leaves two kept RGBA targets for depth and fog.
// Eclipse meters the previous frame's diffuse bloom before drawing the world.
fn meter_camera(size: vec2<i32>) -> vec4<f32> {
    let history = textureLoad(bloom_soft, size - 1, 0).rgb;
    let valid = history.z > 0.0 && frame.reset_reasons == 0u;
    var sum = vec2<f32>(0.0);
    for (var i = 0u; i < 50u; i++) {
        let n = f32((frame.frame_index % 2000u) * 50u + i);
        let uv = 0.15 + 0.70 * fract(vec2<f32>(0.75487765, 0.56984026) * n);
        var light = vec3<f32>(0.0);
        if valid {
            let pos = bloom_uv(uv, vec2<f32>(size), 1u);
            light = textureSampleLevel(bloom_soft, linear_sampler, pos, 0.0).rgb;
        } else {
            light = textureSampleLevel(bloom_quarter, linear_sampler, uv, 0.0).rgb;
        }
        let cones = dot(light, vec3<f32>(0.21, 0.72, 0.07));
        let rods = min(0.08, dot(light, vec3<f32>(0.07, 0.22, 0.71)));
        sum += log(max(vec2<f32>(sqrt(max(0.0, cones)), rods), vec2<f32>(1e-8)));
    }
    var average = exp(sum * 0.02);
    let center = vec2<f32>(0.5);
    let depth = depth_at(center);
    var focus = select(92.0, clamp(length(view_position(center, max(depth, 0.00002))), 0.56, 92.0), depth > 0.0);
    if valid && frame.delta_time > 0.0 {
        let dt = min(frame.delta_time, 0.10);
        // The original retains 95% and 98.5% per frame at 60 Hz.
        average = mix(average, history.xy, exp(-vec2<f32>(3.077598, 0.906818) * dt));
        focus = mix(focus, history.z, exp(-4.1 * dt));
    }
    return vec4<f32>(clamp(average, vec2<f32>(0.00003051757), vec2<f32>(65000.0)), focus, 1.0);
}
