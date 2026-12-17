// Six independent Gaussian lobes in the top-left staircase of a quarter
// resolution texture. Integer edges and half-pixel clamps prevent leakage
// between levels at odd display sizes and during dynamic resolution changes.
fn bloom_bounds(size: vec2<f32>, level: u32) -> vec3<f32> {
    let factor = 1.0 / f32(2u << level);
    let left = floor(size.x * (1.0 - 2.0 * factor));
    let right = floor(size.x * (1.0 - factor));
    return vec3<f32>(left, max(1.0, right - left), max(1.0, floor(size.y * factor)));
}

fn bloom_uv(uv: vec2<f32>, size: vec2<f32>, level: u32) -> vec2<f32> {
    let tile = bloom_bounds(size, level);
    let point = clamp(tile.yz * uv, vec2<f32>(0.5), tile.yz - 0.5);
    return (vec2<f32>(tile.x, 0.0) + point) / size;
}

fn blur_tile(source: texture_2d<f32>, uv: vec2<f32>, vertical: bool) -> vec4<f32> {
    let size = vec2<f32>(textureDimensions(source));
    let pixel = uv * size;
    var l = 0u;
    for (var i = 0u; i < 5u; i += 1u) {
        l += select(0u, 1u, pixel.x >= floor(size.x * (1.0 - 1.0 / f32(2u << i))));
    }
    let tile = bloom_bounds(size, l);
    if pixel.x >= tile.x + tile.y || (vertical && pixel.y >= tile.z) {
        return vec4<f32>(0.0);
    }
    let radius = array<i32, 6>(0, 3, 6, 12, 28, 60)[l];
    let alpha = array<f32, 6>(0.16, 0.16, 0.035, 0.0085, 0.002, 0.0005)[l];
    let center = select(vec2<f32>((pixel.x - tile.x) / tile.y, uv.y),
                        vec2<f32>(uv.x, pixel.y / tile.z), vertical);
    if l == 0u {
        return textureSampleLevel(source, linear_sampler, center, 0.0);
    }
    let axis = select(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0), vertical) / size;
    let step_uv = axis * max(vec2<f32>(1.0), size / vec2<f32>(480.0, 270.0));
    var light = vec3<f32>(0.0);
    var weight = 0.0;
    for (var i = -radius; i <= radius; i += 1) {
        let pos = center + step_uv * (2.0 * f32(i) + 0.5);
        if all(pos > vec2<f32>(0.0)) && all(pos < vec2<f32>(1.0)) {
            let w = exp(f32(i * i) * (-4.0 * alpha));
            light += textureSampleLevel(source, linear_sampler, pos, 0.0).rgb * w;
            weight += w;
        }
    }
    return vec4<f32>(light / max(weight, 1e-6), 1.0);
}
