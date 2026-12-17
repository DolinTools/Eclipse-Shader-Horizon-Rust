fn nether_volume(input: PostInput) -> vec4<f32> {
    let restriction = max(frame.blindness, frame.darkness);
    let visibility = 1.0 - smoothstep(0.03, 0.80, restriction);
    let endpoint = view_position(input.uv, max(input.depth, 0.00005));
    let distance = min(length(endpoint), min(frame.render_distance, 192.0));
    if distance < 0.05 || visibility <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let ray = unit(endpoint);
    // The finest plume structure can cross a whole interval on long rays.
    // Pair complementary offsets to suppress both slice contours and the
    // four-pixel speckle that a single dithered quarter-resolution ray leaves.
    let span = smoothstep(10.0, 28.0, distance);
    let phases = select(1u, select(2u, 3u, cloud_quality == 2u), cloud_quality > 0u && span > 0.0);
    var fog = vec4<f32>(0.0);
    for (var phase = 0u; phase < phases; phase += 1u) {
        let offset = ((f32(phase) + 0.5) / f32(phases) - 0.5) * span;
        fog += nether_fog_along(ray, distance, offset);
    }
    fog /= f32(phases);
    return vec4<f32>(fog.rgb * visibility, mix(1.0, fog.a, visibility));
}
