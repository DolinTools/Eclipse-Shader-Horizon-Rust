fn post(input: PostInput) -> vec4<f32> {
    if bloom_strength <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    var glow = vec3<f32>(0.0);
    let texel = 1.6 / frame.resolution;
    for (var y = -1; y <= 1; y += 1) {
        for (var x = -1; x <= 1; x += 1) {
            let offset = vec2<f32>(f32(x), f32(y)) * texel;
            let c = textureSampleLevel(scene_color, linear_sampler, input.uv + offset, 0.0).rgb;
            let energy = max(c.r, max(c.g, c.b));
            let weight = smoothstep(0.74, 1.85, energy);
            glow += min(c, vec3<f32>(5.0)) * weight;
        }
    }
    return vec4<f32>(glow / 9.0, 1.0);
}
