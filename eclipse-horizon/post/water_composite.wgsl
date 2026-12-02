fn water_volume_light(uv: vec2<f32>, path: f32) -> vec3<f32> {
    let filtered = textureSampleLevel(water_light_quarter, linear_sampler, uv, 0.0);
    let key = path / WATER_VOLUME_RANGE;
    // A bilinear average can match the centre accidentally at a depth edge.
    let edge = fwidth(key);
    if abs(filtered.a - key) < 0.035 && edge < 0.025 {
        return filtered.rgb;
    }
    let dims = vec2<i32>(textureDimensions(water_light_quarter));
    let pixel = uv * vec2<f32>(dims) - 0.5;
    let corner = vec2<i32>(floor(pixel));
    let blend = fract(pixel);
    var light = vec3<f32>(0.0);
    var weight = 0.0;
    for (var row = 0i; row <= 1i; row += 1i) {
        for (var column = 0i; column <= 1i; column += 1i) {
            let offset = vec2<i32>(column, row);
            let cell = clamp(corner + offset, vec2<i32>(0), dims - 1);
            let source = textureLoad(water_light_quarter, cell, 0);
            let bilinear = select(1.0 - blend, blend, offset == vec2<i32>(1));
            let delta = source.a - key;
            let contribution = bilinear.x * bilinear.y / (1.0 + 1600.0 * delta * delta);
            light += source.rgb * contribution;
            weight += contribution;
        }
    }
    return light / max(weight, 0.0001);
}

fn water_composite(uv: vec2<f32>, depth: f32, color: vec3<f32>) -> vec3<f32> {
    if frame.eye_in != 1u || max(frame.blindness, frame.darkness) > 0.1 {
        return color;
    }
    let path = water_volume_path(uv, depth);
    let light = water_volume_light(uv, path.distance);
    let transmission = exp(-WATER_ABSORPTION * path.distance);
    return mix(color, color * transmission + light, 0.55 + 0.45 * frame.in_water);
}
