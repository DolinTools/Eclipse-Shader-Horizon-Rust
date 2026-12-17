fn water_resolve(uv: vec2<f32>, depth: f32, scene: vec3<f32>) -> vec3<f32> {
    if !spatial_aa || frame.has_reflection == 0u || frame.eye_in != 0u {
        return scene;
    }
    let luminance = dot(scene, LUMA);
    let variation = fwidth(luminance) / (0.015 + luminance);
    let temporal = water_history_available();
    let threshold = select(0.035, 0.085, temporal);
    if depth <= 0.0 || variation <= threshold {
        return scene;
    }
    // The water depth is not a material ID. Limit the resolve to fragments
    // on the standing-water plane so a beach or a close branch stays sharp.
    let plane = frame.water_plane - frame.camera_position.y;
    let unjittered = uv - frame.jitter * vec2<f32>(0.5, -0.5);
    let point = view_position(unjittered, depth);
    let pixel_angle = 2.0 * abs(frame.projection_inverse[1].y) / max(frame.resolution.y, 1.0);
    let tolerance = min(0.085, 0.015 + length(point) * pixel_angle * 0.55);
    if abs(point.y - plane) >= tolerance || plane > -0.05 {
        return scene;
    }
    let footprint = dot(point, point) * pixel_angle / max(0.05, -point.y);
    let coverage = 1.0 - smoothstep(0.5 * tolerance, tolerance, abs(point.y - plane));
    let distant = smoothstep(0.01, 0.14, footprint);
    // Four bilinear diagonals form a compact separable 3x3 reconstruction.
    // Suppress isolated solar outliers without clipping the HDR specular lobe.
    var sum = vec3<f32>(0.0);
    var total = 0.0;
    for (var i = 0u; i < 4u; i += 1u) {
        let side = vec2<f32>(f32(i & 1u), f32(i >> 1u)) * 2.0 - 1.0;
        let step = side / frame.resolution;
        let tap_depth = depth_at(uv + step);
        if tap_depth > 0.0 {
            let neighbor = view_position(unjittered + step, tap_depth);
            let height = abs(neighbor.y - plane);
            let same_plane = 1.0 - smoothstep(tolerance, 2.5 * tolerance, height);
            if same_plane > 0.0 {
                let tap_uv = uv + step * mix(0.52, 0.625, distant);
                let value = textureSampleLevel(scene_color, linear_sampler, tap_uv, 0.0).rgb;
                let weight = same_plane / (1.0 + dot(value, LUMA));
                sum += value * weight;
                total += weight;
            }
        }
    }
    // The history resolve already stabilizes low-contrast waves. Retain
    // spatial filtering where bright moving speculars reject that history.
    let gain = select(mix(0.38, 0.77, distant), mix(0.12, 0.45, distant), temporal);
    let amount = coverage * gain * smoothstep(threshold, 0.18, variation);
    return mix(scene, sum / max(total, 0.0001), amount * smoothstep(0.0, 0.06, total));
}

fn water_volume_delta(uv: vec2<f32>, depth: f32, path: f32) -> f32 {
    // Normal post outputs store RGB only. Recover each low-resolution
    // sample's distance from its scene depth, as in Iris's bilateral resolve.
    let other = depth_at(uv);
    if depth <= 0.0 || other <= 0.0 {
        return select(1.0, 0.0, depth == other);
    }
    // With reverse Z the ratio of neighbouring ray lengths is the inverse
    // depth ratio up to the angular correction over a single volume texel.
    return min(path * (depth / other), 1.0) - min(path, 1.0);
}

fn water_volume_light(uv: vec2<f32>, depth: f32, path: f32) -> vec3<f32> {
    let filtered = textureSampleLevel(water_light_quarter, linear_sampler, uv, 0.0);
    let key = path / WATER_VOLUME_RANGE;
    let edge = fwidth(key);
    let dims = vec2<i32>(textureDimensions(water_light_quarter));
    let texel = 1.0 / vec2<f32>(dims);
    let closest = (floor(uv * vec2<f32>(dims)) + 0.5) * texel;
    if abs(water_volume_delta(closest, depth, key)) < 0.035 && edge < 0.025 {
        // Reconstruct a 3x3 neighbourhood for long paths, where the last
        // few exponential strata cover many blocks per sample.
        if path < 3.0 || !spatial_aa {
            return filtered.rgb;
        }
        let step = 0.68 * texel;
        var sum = filtered.rgb;
        var weight = 1.0;
        for (var i = 0u; i < 4u; i += 1u) {
            let side = vec2<f32>(f32(i & 1u), f32(i >> 1u)) * 2.0 - 1.0;
            let tap_uv = uv + side * step;
            let tap = textureSampleLevel(water_light_quarter, linear_sampler, tap_uv, 0.0);
            let delta = water_volume_delta(tap_uv, depth, key);
            let w = 1.0 / (1.0 + 3200.0 * delta * delta);
            sum += tap.rgb * w;
            weight += w;
        }
        return mix(filtered.rgb, sum / weight, smoothstep(3.0, 6.0, path));
    }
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
            let delta = water_volume_delta((vec2<f32>(cell) + 0.5) * texel, depth, key);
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
    let light = water_volume_light(uv, depth, path.distance);
    let transmission = exp(-WATER_ABSORPTION * path.distance);
    let floor_light = exp(-WATER_ABSORPTION * 50.0) * WATER_SCATTER * saturate(path.distance / WATER_FOG_RANGE);
    let volume = color * transmission + light + floor_light;
    return mix(color, volume, 0.55 + 0.45 * frame.in_water);
}
