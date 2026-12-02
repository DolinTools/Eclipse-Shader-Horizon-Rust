fn indirect_weighted(uv: vec2<f32>, depth: f32) -> vec4<f32> {
    let size = vec2<f32>(textureDimensions(indirect_view));
    let texel = 1.0 / size;
    let grid = uv * size - 0.5;
    let base = (floor(grid) + 0.5) * texel;
    let fraction = fract(grid);
    var color = vec4<f32>(0.0);
    var total = 0.0;
    for (var i = 0u; i < 4u; i += 1u) {
        let corner = vec2<f32>(f32(i & 1u), f32(i >> 1u));
        let sample_uv = clamp(base + corner * texel, texel * 0.5, 1.0 - texel * 0.5);
        let sample_depth = depth_at(sample_uv);
        let bilinear = (1.0 - abs(fraction.x - corner.x)) * (1.0 - abs(fraction.y - corner.y));
        let closeness = exp2(-42.0 * abs(sample_depth - depth) / max(depth, 0.00010));
        let weight = bilinear * closeness;
        color += textureSampleLevel(indirect_view, nearest_sampler, sample_uv, 0.0) * weight;
        total += weight;
    }
    return select(vec4<f32>(0.0, 0.0, 0.0, 1.0), color / max(total, 0.0001), total >= 0.03);
}

fn resolve_weight(color: vec3<f32>) -> vec3<f32> {
    return color / (1.0 + max(color.r, max(color.g, color.b)));
}

fn end_silhouette(color: vec3<f32>, input: PostInput, backdrop: vec3<f32>, distance: f32) -> vec3<f32> {
    let fade = smoothstep(75.0, 200.0, distance);
    if fade == 0.0 {
        return color;
    }

    // Horizon averages the four HDR colors but keeps the second-nearest depth.
    // Replace the uncovered share of the old sky on distant partially covered edges.
    let pixel = 1.0 / vec2<f32>(textureDimensions(scene_depth));
    let mixed = resolve_weight(color);
    var corrected = mixed;
    var replacement = 0.0;
    let axes = array<vec2<f32>, 4>(vec2<f32>(1, 0), vec2<f32>(-1, 0), vec2<f32>(0, 1), vec2<f32>(0, -1));
    for (var i = 0u; i < 4u; i += 1u) {
        let axis = axes[i] * pixel;
        let sky_uv = input.uv + axis;
        if depth_at(sky_uv) != 0.0 {
            continue;
        }
        let ground_uv = input.uv - axis;
        if abs(depth_at(ground_uv) - input.depth) > input.depth * 0.10 {
            continue;
        }
        let sky_color = resolve_weight(textureSampleLevel(scene_color, nearest_sampler, sky_uv, 0.0).rgb);
        let ground = resolve_weight(textureSampleLevel(scene_color, nearest_sampler, ground_uv, 0.0).rgb);
        let range = ground - sky_color;
        let contrast = dot(range, range);
        let uncovered = 1.0 - dot(mixed - sky_color, range) / max(contrast, 1e-5);
        let missing = smoothstep(0.09, 0.22, uncovered) * clamp(uncovered, 0.0, 0.5) * fade;
        if contrast > 0.00025 && missing > replacement {
            let replacement_sky = resolve_weight(backdrop);
            corrected = mixed + max(replacement_sky - sky_color, vec3<f32>(0.0)) * missing;
            replacement = missing;
        }
    }
    return select(color, corrected / max(0.04, 1.0 - max(corrected.r, max(corrected.g, corrected.b))), replacement > 0.0);
}

fn dimension_volume(input: PostInput) -> vec4<f32> {
    let size = vec2<f32>(textureDimensions(shafts_quarter));
    let grid = input.uv * size - 0.5;
    let fraction = fract(grid);
    var result = vec4<f32>(0.0);
    var weights = 0.0;
    for (var i = 0u; i < 4u; i += 1u) {
        let corner = vec2<f32>(f32(i & 1u), f32(i >> 1u));
        let uv = (clamp(floor(grid) + corner, vec2<f32>(0.0), size - 1.0) + 0.5) / size;
        let depth = depth_at(uv);
        let same_sky = (depth == 0.0) == (input.depth == 0.0);
        let relative_depth = abs(depth - input.depth) / max(max(depth, input.depth), 1e-6);
        let weight = (1.0 - abs(fraction.x - corner.x)) * (1.0 - abs(fraction.y - corner.y))
            * select(0.0, exp2(-10.0 * relative_depth), same_sky);
        result += textureSampleLevel(shafts_quarter, nearest_sampler, uv, 0.0) * weight;
        weights += weight;
    }
    if weights >= 0.035 {
        return result / weights;
    }
    // A thin foreground feature can fall between all four taps at quarter resolution.
    // Retain more of the interpolated air when the depth is nearly at the horizon.
    let fallback = textureSampleLevel(shafts_quarter, linear_sampler, input.uv, 0.0);
    let distance = length(view_position(input.uv, max(input.depth, 1e-6)));
    return mix(vec4<f32>(0.0, 0.0, 0.0, 1.0), fallback, smoothstep(4.0, 110.0, distance));
}

fn post(input: PostInput) -> vec4<f32> {
    var color = textureSampleLevel(scene_color, linear_sampler, input.uv, 0.0).rgb;
    let clear_air = frame.eye_in == 0u && frame.blindness < 0.8;
    let dimensional_air = clear_air && (frame.dimension == 1 || frame.dimension == -1);
    let depth_edge = fwidth(input.depth) > max(0.000006, input.depth * 0.09);
    if frame.dimension == 1 && clear_air {
        let vision = 1.0 - max(frame.blindness, frame.darkness);
        if input.depth == 0.0 {
            let ray = unit(view_position(input.uv, 0.001) - view_position(input.uv, 0.5));
            color = max(color, (end_air(ray) + stars_on_sphere(ray) * 0.36) * vision);
        } else {
            let point = view_position(input.uv, input.depth);
            color = end_silhouette(color, input, end_air(unit(point)) * vision, length(point));
        }
    }
    if input.depth > 0.0 && (ambient_strength > 0.0 || screen_contact || bounce_strength > 0.0 || camera_torch) {
        let indirect = indirect_weighted(input.uv, input.depth);
        let emissive = smoothstep(0.88, 1.65, max(color.r, max(color.g, color.b)));
        color = color * mix(indirect.a, 1.0, emissive) + indirect.rgb * (1.0 - emissive);
    }
    color = cloud_scene_overlay(color, input);
    var shafts = vec3<f32>(0.0);
    var clarity = 1.0;
    if dimensional_air || (frame.dimension == 0 && (shafts_strength > 0.0 || dust_storms || snow_storms || camera_torch)) {
        var fog = vec4<f32>(0.0, 0.0, 0.0, 1.0);
        if dimensional_air || (depth_edge && clear_air && shafts_strength > 0.0) {
            fog = dimension_volume(input);
        } else {
            fog = textureSampleLevel(shafts_quarter, linear_sampler, input.uv, 0.0);
        }
        color *= fog.a;
        shafts = fog.rgb;
        clarity = fog.a;
    }
    if bloom_strength > 0.0 {
        let bloom = textureSampleLevel(bloom_soft, linear_sampler, input.uv, 0.0).rgb;
        color += bloom * (bloom_strength + 0.45 * (1.0 - clarity) * (1.0 + frame.rain));
    }
    color += shafts;
    color = water_composite(input.uv, input.depth, color);
    let eye = textureLoad(exposure_state, vec2<i32>(0), 0);
    if eye_adaptation && eye.w > 0.0 {
        color *= eye.x;
    }
    if purkinje_strength > 0.0 && eye.w > 0.0 {
        let rod_light = dot(color, vec3<f32>(0.14, 0.64, 0.22));
        let rod_color = vec3<f32>(0.66, 0.87, 1.28) * rod_light;
        let dark = eye.y * (1.0 - smoothstep(0.045, 0.21, rod_light));
        color = mix(color, rod_color, saturate(dark * purkinje_strength));
    }
    return vec4<f32>(max(color, vec3<f32>(0.0)), 1.0);
}
