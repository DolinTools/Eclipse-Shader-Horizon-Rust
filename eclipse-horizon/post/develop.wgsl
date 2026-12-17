fn post(input: PostInput) -> vec4<f32> {
    let uv = input.uv;
    let scene = textureSampleLevel(stable_scene, linear_sampler, uv, 0.0);
    let eye = textureLoad(bloom_soft, vec2<i32>(textureDimensions(bloom_soft)) - vec2<i32>(1, 2), 0);
    let delta = abs(uv - 0.5);
    let vignette = max(0.0, 1.5 - 2.0 * dot(delta, delta));
    let glow = select(0.5, 1.0, frame.eye_in == 1u) * 0.75 * (1.0 + frame.rain);
    let fade = saturate(1.0 - pow(max(delta.x, delta.y) * 2.0, 15.0));
    var clarity = textureSampleLevel(shafts_quarter, linear_sampler, uv, 0.0).a;
    if frame.eye_in == 1u {
        clarity = water_bloom_clarity(uv, input.depth);
    }
    let mist = saturate((1.0 - clarity) * glow * (1.0 - 0.3 * eye.y)) * fade;
    var light = scene.rgb;
    if bloom_strength > 0.0 || mist > 0.0 {
        // A weighted pyramid for lens scatter, an equal mix for atmospheric bloom.
        let weights = array<f32, 6>(0.5, 1.0 / 3.0, 1.0 / 5.5, 0.125, 0.1, 1.0 / 12.0);
        let size = vec2<f32>(textureDimensions(bloom_soft));
        let first = textureSampleLevel(bloom_quarter, linear_sampler, uv, 0.0).rgb;
        var scatter = first;
        var fog = first;
        var total = 1.0;
        for (var level = 0u; level < 6u; level += 1u) {
            let radiance = textureSampleLevel(bloom_soft, linear_sampler, bloom_uv(uv, size, level), 0.0).rgb;
            scatter += radiance * weights[level];
            total += weights[level];
            fog += radiance;
        }
        light = mix(light, fog / 7.0, mist) + scatter * (saturate(bloom_strength) * vignette / total);
    }
    light *= eye.x;
    if eye.y > 0.0 {
        let scotopic = dot(light, vec3<f32>(0.15, 0.30, 0.55));
        let intensity = dot(light, vec3<f32>(0.85, 0.70, 0.45)) * 200.0;
        let blend = mix(1.0, intensity / (2.5 + intensity), eye.y);
        light = mix(scotopic * vec3<f32>(0.4, 0.7, 1.0) * 5.0, light, blend);
    }
    return vec4<f32>(clamp(light, vec3<f32>(0.0), vec3<f32>(65000.0)), 1.0);
}
