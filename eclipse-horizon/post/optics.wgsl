fn optical_source(uv: vec2<f32>) -> vec3<f32> {
    return textureSampleLevel(lit_frame, linear_sampler, uv, 0.0).rgb;
}

fn perceptual_luma(color: vec3<f32>) -> f32 {
    let lum = max(0.0, dot(color, LUMA));
    return sqrt(lum / (1.0 + lum));
}

fn filter_edges(uv: vec2<f32>, base: vec3<f32>) -> vec3<f32> {
    if !spatial_aa && sharpen_amount <= 0.0 {
        return base;
    }
    let px = 1.0 / vec2<f32>(textureDimensions(lit_frame));
    let x = vec2<f32>(px.x, 0.0);
    let y = vec2<f32>(0.0, px.y);
    let left = optical_source(uv - x);
    let right = optical_source(uv + x);
    let top = optical_source(uv - y);
    let bottom = optical_source(uv + y);
    let center = perceptual_luma(base);
    let neighbours = vec4<f32>(perceptual_luma(left), perceptual_luma(right), perceptual_luma(top), perceptual_luma(bottom));
    let dark = min(center, min(min(neighbours.x, neighbours.y), min(neighbours.z, neighbours.w)));
    let light = max(center, max(max(neighbours.x, neighbours.y), max(neighbours.z, neighbours.w)));
    let contrast = light - dark;
    let threshold = max(0.028, 0.125 * light);
    var filtered = base;
    var smoothing = 0.0;
    if spatial_aa && contrast > threshold {
        let top_left = perceptual_luma(optical_source(uv - x - y));
        let top_right = perceptual_luma(optical_source(uv + x - y));
        let bottom_left = perceptual_luma(optical_source(uv - x + y));
        let bottom_right = perceptual_luma(optical_source(uv + x + y));
        let edge_x = 2.0 * abs(2.0 * center - neighbours.x - neighbours.y)
            + abs(2.0 * neighbours.z - top_left - top_right)
            + abs(2.0 * neighbours.w - bottom_left - bottom_right);
        let edge_y = 2.0 * abs(2.0 * center - neighbours.z - neighbours.w)
            + abs(2.0 * neighbours.x - top_left - bottom_left)
            + abs(2.0 * neighbours.y - top_right - bottom_right);
        let across_x = edge_x > edge_y;
        let negative = select(neighbours.z, neighbours.x, across_x);
        let positive = select(neighbours.w, neighbours.y, across_x);
        let gradient = vec2<f32>(negative, positive) - center;
        let positive_side = abs(gradient.y) > abs(gradient.x);
        let across = select(y, x, across_x) * select(-1.0, 1.0, positive_side);
        let along = select(x, y, across_x);
        let delta = select(gradient.x, gradient.y, positive_side);

        let average = (dot(neighbours, vec4<f32>(2.0)) + top_left + top_right + bottom_left + bottom_right) / 12.0;
        let detail = smoothstep(0.0, 1.0, abs(center - average) / contrast);
        let confidence = smoothstep(threshold, threshold * 1.8, contrast);
        let thin = gradient.x * gradient.y > 0.0 && min(abs(gradient.x), abs(gradient.y)) > contrast * 0.42;
        if thin {
            // A one-pixel ridge or periodic pattern has contrast on both sides.
            let side_average = select(top + bottom, left + right, across_x) * 0.5;
            let directionality = abs(edge_x - edge_y) / max(max(edge_x, edge_y), 1e-6);
            let point_protection = mix(0.42, 1.0, smoothstep(0.12, 0.55, directionality));
            smoothing = min(0.42, detail * 0.57) * confidence * point_protection;
            filtered = mix(base, side_average, smoothing);
        } else {
            // Locate the ends along the edge, then resolve its coverage across it.
            let edge_center = uv + 0.5 * across;
            let edge_luma = center + delta * 0.5;
            let end_threshold = abs(delta) * 0.25;
            var before = perceptual_luma(optical_source(edge_center - along * 1.5)) - edge_luma;
            var after = perceptual_luma(optical_source(edge_center + along * 1.5)) - edge_luma;
            var before_distance = 1.5;
            var after_distance = 1.5;
            if abs(before) < end_threshold {
                before = perceptual_luma(optical_source(edge_center - along * 4.0)) - edge_luma;
                before_distance = select(8.0, 4.0, abs(before) >= end_threshold);
            }
            if abs(after) < end_threshold {
                after = perceptual_luma(optical_source(edge_center + along * 4.0)) - edge_luma;
                after_distance = select(8.0, 4.0, abs(after) >= end_threshold);
            }
            let closest = select(after, before, before_distance < after_distance);
            let valid_end = abs(closest) >= end_threshold && (closest < 0.0) != (delta > 0.0);
            let geometric = 0.5 - min(before_distance, after_distance) / (before_distance + after_distance);
            let blend = max(detail * detail * 0.62, select(0.0, geometric, valid_end));
            smoothing = min(0.49, blend) * confidence;
            filtered = optical_source(uv + across * smoothing);
        }
    }
    let low = min(base, min(min(left, right), min(top, bottom)));
    let high = max(base, max(max(left, right), max(top, bottom)));
    if sharpen_amount > 0.0 {
        let average = (left + right + top + bottom) * 0.25;
        // Local contrast also protects thin features the resolve is trying to smooth.
        let edge_gain = mix(0.44, 0.085, smoothstep(threshold * 0.65, threshold * 2.3, contrast));
        let gain = sharpen_amount * (1.0 - smoothing * 2.0) * edge_gain;
        filtered = clamp(filtered + (filtered - average) * gain, low, high);
    }
    return filtered;
}

fn focus_blur(uv: vec2<f32>, depth: f32, base: vec3<f32>) -> vec3<f32> {
    if aperture <= 0.0 {
        return base;
    }
    let eye_state = textureLoad(bloom_soft, vec2<i32>(textureDimensions(bloom_soft)) - vec2<i32>(1, 2), 0);
    let focus = clamp(select(eye_state.z, focus_distance, focus_distance > 0.0), 0.52, 96.0);
    let plane = select(125.0, length(view_position(uv, max(depth, 0.00002))), depth > 0.0);
    let coc = clamp(abs(1.0 - focus / max(0.38, plane)) * aperture, 0.0, 3.0);
    if coc < 0.06 {
        return base;
    }
    let pixel = 1.0 / vec2<f32>(textureDimensions(lit_frame));
    let radius = coc * 8.5 * pixel * vec2<f32>(bokeh_wide, 1.0);
    var color = base;
    var total = 1.0;
    for (var i = 0u; i < 12u; i += 1u) {
        let angle = f32(i) * 2.399963;
        let polygon = 0.88 / max(0.86, cos(TAU / 6.0 * (fract(angle * (6.0 / TAU)) - 0.5)));
        let uv_sample = uv + vec2<f32>(cos(angle), sin(angle)) * radius * polygon * sqrt((f32(i) + 0.5) / 12.0);
        let nearby = depth_at(uv_sample);
        let foreground = smoothstep(0.04, 0.50, (nearby - depth) / max(0.0001, nearby));
        let weight = 1.0 - 0.88 * foreground * smoothstep(focus, focus * 1.32, plane);
        color += optical_source(uv_sample) * weight;
        total += weight;
    }
    return mix(base, color / total, smoothstep(0.05, 0.40, coc));
}

fn blur_motion(uv: vec2<f32>, depth: f32, base: vec3<f32>) -> vec3<f32> {
    if shutter_amount <= 0.0 || frame.delta_time <= 0.0 || frame.reset_reasons != 0u {
        return base;
    }
    let point = view_position(uv, max(depth, 0.00008));
    let previous_clip = frame.previous_view_projection * vec4<f32>(point + frame.camera_motion * select(0.0, 1.0, depth > 0.0), 1.0);
    if previous_clip.w <= 0.0 {
        return base;
    }
    let last = previous_clip.xy / previous_clip.w * vec2<f32>(0.5, -0.5) + 0.5;
    let velocity = last - uv;
    let scale = min(0.040 / max(length(velocity), 0.0001), min(2.0, 1.0 / (frame.delta_time * 60.0)) * shutter_amount);
    let stroke = velocity * scale;
    if length(stroke / (1.0 / frame.resolution)) < 0.6 {
        return base;
    }
    var sum = base;
    var total = 1.0;
    for (var i = 1u; i <= 6u; i += 1u) {
        let u = f32(i) / 6.0;
        let sample_uv = uv + stroke * u;
        let sample_depth = depth_at(sample_uv);
        let valid = 1.0 - smoothstep(0.10, 0.62, abs(sample_depth - depth) / max(0.00009, max(depth, sample_depth)));
        let weight = (1.0 - 0.64 * u) * valid;
        sum += optical_source(sample_uv) * weight;
        total += weight;
    }
    return sum / total;
}

fn lava_lens_uv(uv: vec2<f32>, contact: f32) -> vec2<f32> {
    // The original drives the flame distortion from contact with lava or fire.
    // The shader API exposes eased contact with lava through frame.in_lava.
    let aspect = frame.resolution.x / max(1.0, frame.resolution.y);
    let radial = uv - 0.5;
    let noise_uv = vec2<f32>(radial.x * aspect, radial.y) * (0.22 + 0.26 * contact)
        + vec2<f32>(0.33, frame.time * 0.20);
    let flame = textureSampleLevel(cloud_noise, cloud_noise_sampler, noise_uv, 0.0).b;
    let distortion = contact * smoothstep(0.02, 0.94, uv.y) * (0.012 + 0.047 * flame);
    return uv - radial * distortion;
}

fn wet_lens_uv(uv: vec2<f32>, contact: f32) -> vec2<f32> {
    let aspect = frame.resolution.x / max(1.0, frame.resolution.y);
    let scale = vec2<f32>(0.50 * aspect, 0.25 + 0.25 * contact * contact);
    let drainage = vec2<f32>(0.0, 1.0 - contact);
    let drops = textureSampleLevel(cloud_noise, cloud_noise_sampler, (uv - drainage) * scale, 0.0).r;
    let mask = sqrt(saturate((drops - (1.0 - sqrt(contact)) * 0.70) * (1.0 + contact)));
    return uv + (0.5 - uv) * (0.14 * contact * mask);
}

override iris_fisheye: bool = true;

fn post(input: PostInput) -> vec4<f32> {
    var uv = input.uv;
    var depth = input.depth;
    if iris_fisheye {
        let radial = uv - 0.5;
        uv -= radial * (0.20 * dot(radial, radial));
    }
    if nether_heat && frame.in_lava > 0.015 {
        uv = lava_lens_uv(uv, smoothstep(0.015, 0.85, frame.in_lava));
    }
    if wet_lens && frame.eye_in == 0u && frame.in_water > 0.035 && max(frame.blindness, frame.darkness) < 0.1 {
        uv = wet_lens_uv(uv, smoothstep(0.035, 0.98, frame.in_water));
    }
    if temporal_aa {
        // composite6.fsh centres the temporal filter half a texel to the
        // lower left. Apply it once at the lens read, with Y down in WGSL.
        // History, depth and SSR stay in the renderer's own projection.
        let texel = 1.0 / vec2<f32>(textureDimensions(lit_frame));
        uv = clamp(uv + vec2<f32>(-0.5, 0.5) * texel,
                   vec2<f32>(0.0, 1.5 * texel.y), vec2<f32>(1.0 - 1.5 * texel.x, 1.0));
    }
    if any(uv != input.uv) && (aperture > 0.0 || shutter_amount > 0.0) {
        depth = depth_at(uv);
    }
    var color = filter_edges(uv, optical_source(uv));
    color = focus_blur(uv, depth, color);
    color = blur_motion(uv, depth, color);
    if chromatic_amount > 0.0 {
        let radial = uv - 0.5;
        let offset = radial * dot(radial, radial) * 0.019 * chromatic_amount;
        let sharp = optical_source(uv);
        let delta = vec3<f32>(optical_source(uv + offset).r - sharp.r, 0.0, optical_source(uv - offset).b - sharp.b);
        color += delta;
    }
    return vec4<f32>(max(color, vec3<f32>(0.0)), 1.0);
}
