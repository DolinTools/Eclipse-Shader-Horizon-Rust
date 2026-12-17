fn perceptual_luma(color: vec3<f32>) -> f32 {
    let lum = max(0.0, dot(color, LUMA));
    return sqrt(lum / (1.0 + lum));
}

// The client does not jitter its projection for a pack with post passes.
// Reproject the unjittered depth before applying lens distortion.
fn temporal_resolve(uv: vec2<f32>, depth: f32, filtered: vec3<f32>, low: vec3<f32>, high: vec3<f32>) -> vec3<f32> {
    let position = view_position(uv, max(depth, 1e-6));
    let anchor = position + select(vec3<f32>(0.0), frame.camera_motion, depth > 0.0);
    let clip = frame.previous_view_projection * vec4<f32>(anchor, 1.0);
    if clip.w <= 0.0 {
        return filtered;
    }
    let ndc = clip.xyz / clip.w;
    let last_uv = ndc.xy * vec2<f32>(0.5, -0.5) + 0.5;
    if any(last_uv <= vec2<f32>(0.0)) || any(last_uv >= vec2<f32>(1.0)) {
        return filtered;
    }
    let old = textureSampleLevel(stable_scene_previous, linear_sampler, last_uv, 0.0);
    let previous_depth = select(1e-8, max(ndc.z, 1e-8), depth > 0.0);
    let difference = abs(old.a - log2(previous_depth));
    if difference > 0.12 {
        return filtered;
    }
    // Reject disocclusions, hands, moving highlights and animated foliage.
    // Limiting the accepted color to the local range prevents trails in shade.
    let gap = abs(perceptual_luma(old.rgb) - perceptual_luma(filtered));
    let speed = length((uv - last_uv) * frame.resolution);
    let blend = (1.0 - smoothstep(0.025, 0.12, difference))
        * (1.0 - smoothstep(0.022, 0.145, gap)) * mix(0.64, 0.31, smoothstep(0.2, 12.0, speed));
    return mix(filtered, clamp(old.rgb, low, high), blend);
}

fn post(input: PostInput) -> vec4<f32> {
    let uv = input.uv;
    let center = textureSampleLevel(linear_scene, nearest_sampler, uv, 0.0);
    let log_depth = log2(max(input.depth, 1e-8));
    if !temporal_aa || frame.reset_reasons != 0u || frame.delta_time <= 0.0 || frame.delta_time > 0.16 {
        return vec4<f32>(center.rgb, log_depth);
    }
    let px = 1.0 / vec2<f32>(textureDimensions(linear_scene));
    let x = vec2<f32>(px.x, 0.0);
    let y = vec2<f32>(0.0, px.y);
    let left = textureSampleLevel(linear_scene, nearest_sampler, uv - x, 0.0).rgb;
    let right = textureSampleLevel(linear_scene, nearest_sampler, uv + x, 0.0).rgb;
    let top = textureSampleLevel(linear_scene, nearest_sampler, uv - y, 0.0).rgb;
    let bottom = textureSampleLevel(linear_scene, nearest_sampler, uv + y, 0.0).rgb;
    let low = min(center.rgb, min(min(left, right), min(top, bottom)));
    let high = max(center.rgb, max(max(left, right), max(top, bottom)));
    return vec4<f32>(temporal_resolve(uv, input.depth, center.rgb, low, high), log_depth);
}
