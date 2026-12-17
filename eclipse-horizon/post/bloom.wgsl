fn post(input: PostInput) -> vec4<f32> {
    return reduce_hdr(stable_scene, input.uv);
}
