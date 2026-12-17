fn post(input: PostInput) -> vec4<f32> {
    let size = vec2<i32>(textureDimensions(bloom_horizontal));
    let cell = size - vec2<i32>(input.pixel);
    if cell.x == 1 && cell.y <= 2 {
        let meter = textureLoad(bloom_horizontal, size - 1, 0).rgb;
        if cell.y == 1 {
            return vec4<f32>(meter, 1.0);
        }
        let gain = select(1.0, 0.35 / log(meter.x + 1.05), eye_adaptation);
        let response = select(clamp(log(3.0) - 0.1, 0.0, 2.0),
            max(0.012 / log2(meter.y + 1.002) - 0.1, 0.0) * 1.2, eye_adaptation);
        let rods = saturate(gain * gain) * saturate(response / (1.0 + response) * purkinje_strength);
        return vec4<f32>(gain, rods, meter.z, 1.0);
    }
    return blur_tile(bloom_horizontal, input.uv, true);
}
