fn post(input: PostInput) -> vec4<f32> {
    if bloom_strength <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    var glow = vec3<f32>(0.0);
    let texel = 1.45 / vec2<f32>(textureDimensions(bloom_quarter));
    for (var y = -1; y <= 1; y += 1) {
        for (var x = -1; x <= 1; x += 1) {
            let offset = vec2<f32>(f32(x), f32(y));
            let weight = exp(-dot(offset, offset) * 0.62);
            glow += textureSampleLevel(bloom_quarter, linear_sampler, input.uv + offset * texel, 0.0).rgb * weight;
        }
    }
    let axis_weight = 1.0 + 2.0 * exp(-0.62);
    return vec4<f32>(glow / (axis_weight * axis_weight), 1.0);
}
