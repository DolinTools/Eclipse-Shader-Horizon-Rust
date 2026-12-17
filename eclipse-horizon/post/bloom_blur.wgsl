fn post(input: PostInput) -> vec4<f32> {
    let size = vec2<i32>(textureDimensions(bloom_quarter));
    if all(vec2<i32>(input.pixel) == size - 1) {
        return meter_camera(size);
    }
    return blur_tile(bloom_quarter, input.uv, false);
}
