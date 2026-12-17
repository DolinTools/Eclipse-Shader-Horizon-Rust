// A symmetric 13-tap downsample. Keep all radiance, including dark colors:
// the same pyramid feeds light scattering, eye adaptation and fog.
fn reduce_hdr(source: texture_2d<f32>, uv: vec2<f32>) -> vec4<f32> {
    let p = 1.5 / vec2<f32>(textureDimensions(source));
    var light = textureSampleLevel(source, linear_sampler, uv, 0.0).rgb * 0.125;
    for (var i = 0u; i < 4u; i += 1u) {
        let corner = vec2<f32>(f32(i & 1u), f32(i >> 1u)) * 2.0 - 1.0;
        let cross_offset = vec2<f32>(corner.x + corner.y, corner.x - corner.y);
        light += textureSampleLevel(source, linear_sampler, uv + p * corner, 0.0).rgb * 0.125;
        light += textureSampleLevel(source, linear_sampler, uv + p * cross_offset, 0.0).rgb * 0.0625;
        light += textureSampleLevel(source, linear_sampler, uv + 2.0 * p * corner, 0.0).rgb * 0.03125;
    }
    return vec4<f32>(light, 1.0);
}
