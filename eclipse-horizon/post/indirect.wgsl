// Horizon's terrain buffer stores the shading normal when the material writes it.
// Reconstruct from the nearer depth neighbours on edges and on non-terrain draws.
fn post_normal(uv: vec2<f32>, depth: f32, point: vec3<f32>, surface: SurfaceData) -> vec3<f32> {
    if surface.present {
        return surface.normal;
    }
    let step = 1.4 / frame.resolution;
    let left = uv - vec2<f32>(step.x, 0.0);
    let right = uv + vec2<f32>(step.x, 0.0);
    let top = uv - vec2<f32>(0.0, step.y);
    let bottom = uv + vec2<f32>(0.0, step.y);
    let d = vec4<f32>(depth_at(left), depth_at(right), depth_at(top), depth_at(bottom));
    var dx = view_position(right, max(d.y, 0.00001)) - point;
    var dy = view_position(bottom, max(d.w, 0.00001)) - point;
    if abs(d.x - depth) < abs(d.y - depth) {
        dx = point - view_position(left, max(d.x, 0.00001));
    }
    if abs(d.z - depth) < abs(d.w - depth) {
        dy = point - view_position(top, max(d.z, 0.00001));
    }
    let n = cross(dy, dx);
    return select(unit(-point), unit(n), dot(n, n) > 1e-9);
}

fn contact_occlusion(point: vec3<f32>, normal: vec3<f32>, direction: vec3<f32>, end_light: bool) -> f32 {
    let facing = dot(normal, direction);
    if facing <= 0.06 || dot(direction, direction) < 0.5 {
        return 0.0;
    }
    let length_limit = select(3.8, 13.5, end_light);
    let thickness = select(0.29, 0.80, end_light);
    let correction = 0.11 * normal;
    var hit = 0.0;
    for (var i = 0u; i < 7u; i += 1u) {
        let t = (f32(i) + 1.0) / 7.0;
        let p = point + correction + direction * (0.20 + t * t * length_limit);
        let clip = frame.projection * frame.view * vec4<f32>(p, 1.0);
        if clip.w <= 0.0 {
            break;
        }
        let uv = clip.xy / clip.w * vec2<f32>(0.5, -0.5) + 0.5;
        if min(uv.x, uv.y) <= 0.002 || max(uv.x, uv.y) >= 0.998 {
            break;
        }
        let depth = depth_at(uv);
        if depth > clip.z / clip.w {
            let sample = view_position(uv, depth);
            let gap = length(p) - length(sample);
            let blocker = smoothstep(0.045, 0.16, gap) * (1.0 - smoothstep(thickness, thickness + 0.65, gap));
            hit = max(hit, blocker * (1.0 - t * 0.52));
        }
    }
    return hit * smoothstep(0.06, 0.48, facing);
}

fn post(input: PostInput) -> vec4<f32> {
    if input.depth <= 0.0 || (ambient_strength <= 0.0 && !screen_contact && bounce_strength <= 0.0 && !camera_torch) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let point = view_position(input.uv, input.depth);
    let dist = length(point);
    let range = max(56.0, frame.render_distance * 0.62);
    if dist >= range {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let focal = abs(frame.projection[1].y) * frame.resolution.y * 0.5;
    let radius = mix(1.55, 2.8, min(f32(ambient_detail), 2.0) * 0.5);
    let pixels_per_block = focal / max(1.2, dist);
    let spacing = min(72.0, radius * pixels_per_block);
    let distance_fade = 1.0 - smoothstep(range * 0.68, range, dist);
    // The AO image runs at half resolution. Fewer than two texels across its
    // sampling radius give unstable estimates on distant terrain and LOD edges.
    var ambient = select(0.0, smoothstep(4.0, 10.0, spacing) * distance_fade,
        ambient_strength > 0.0 || bounce_strength > 0.0);
    let end_light = frame.dimension == 1;
    let sun_contact = frame.dimension == 0 && frame.sun_direction.y > 0.08 && frame.eye_in == 0u && frame.rain < 0.78;
    let contact_fade = select(0.0, smoothstep(2.6, 5.2, select(0.67, 1.08, end_light) * pixels_per_block) * distance_fade,
        screen_contact && (end_light || sun_contact));
    let torch_fade = select(0.0, 1.0 - smoothstep(torch_reach * 0.60, torch_reach, dist), camera_torch);
    let direct = max(contact_fade, torch_fade);
    if max(ambient, direct) <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let pixel = clamp(vec2<i32>(input.uv * frame.resolution), vec2<i32>(0), vec2<i32>(frame.resolution) - 1);
    let surface = surface_at(pixel);
    let near_water_plane = frame.has_reflection == 1u
        && abs(point.y + frame.camera_position.y - frame.water_plane) < 0.2;
    if !surface.present && (frame.eye_in == 1u || near_water_plane) {
        // The water interface has depth for refraction but carries no solid normal.
        // Treating that plane as an opaque receiver darkens its entire silhouette.
        ambient = 0.0;
    }
    let coverage = max(ambient, direct);
    if coverage <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let normal = post_normal(input.uv, input.depth, point, surface);
    let taps = 6u + 3u * ambient_detail;
    var occ = 0.0;
    var bounce = vec3<f32>(0.0);
    if ambient > 0.0 {
        let rotation = TAU * hash21(floor(input.pixel)) + f32(frame.frame_index % 13u) * 2.399963;
        for (var i = 0u; i < taps; i += 1u) {
            let angle = rotation + f32(i) * 2.399963;
            let ring = sqrt((f32(i) + 0.45) / f32(taps));
            let uv = input.uv + vec2<f32>(cos(angle), sin(angle)) * (ring * spacing) / frame.resolution;
            let depth = depth_at(uv);
            if depth <= 0.0 || min(uv.x, uv.y) <= 0.0 || max(uv.x, uv.y) >= 1.0 {
                continue;
            }
            let delta = view_position(uv, depth) - point;
            let distance = length(delta);
            let falloff = 1.0 - smoothstep(radius * 0.33, radius, distance);
            let hemi = saturate(dot(normal, delta) / max(0.12, distance) - 0.105);
            let weight = hemi * falloff;
            occ += weight;
            if bounce_strength > 0.0 && weight > 0.12 {
                let color = textureSampleLevel(scene_color, linear_sampler, uv, 0.0).rgb;
                bounce += min(color, vec3<f32>(2.0)) * weight;
            }
        }
    }

    var contact = 0.0;
    if contact_fade > 0.0 {
        if end_light {
            contact = contact_occlusion(point, normal, unit(END_LIGHT - frame.camera_position - point), true) * 0.66;
        } else {
            contact = contact_occlusion(point, normal, frame.sun_direction, false) * 0.23 * solar_visibility(eclipse_orbit(eclipse_mode));
        }
    }
    let visibility = max(0.48, 1.0 - occ * ambient_strength * ambient * 2.15 / f32(taps) - contact * contact_fade);
    var reflected = bounce * (bounce_strength * ambient / f32(taps));
    if torch_fade > 0.0 {
        let origin = (frame.view_inverse * vec4<f32>(0.23, -0.19, 0.0, 0.0)).xyz;
        let from_lamp = point - origin;
        let forward = -(frame.view_inverse[2].xyz);
        let band = smoothstep(0.89, 0.985, dot(unit(from_lamp), forward));
        let diffuse = 0.13 + 0.87 * saturate(dot(normal, -unit(from_lamp)));
        let attenuation = 1.0 / (1.0 + dot(from_lamp, from_lamp) * 0.040);
        let surface_color = textureSampleLevel(scene_color, linear_sampler, input.uv, 0.0).rgb;
        let lamp_color = mix(vec3<f32>(0.18), min(2.2 * surface_color, vec3<f32>(0.75)), 0.60);
        reflected += vec3<f32>(1.0, 0.76, 0.52) * lamp_color * (1.34 * band * diffuse * torch_fade * attenuation);
    }
    var result = vec4<f32>(reflected, visibility);

    // The installed client exposes previous camera matrices. Constrain the history
    // to a small neighbourhood of the current estimate to limit disocclusion ghosts.
    if frame.delta_time > 0.0 && frame.reset_reasons == 0u {
        let old = frame.previous_view_projection * vec4<f32>(point + frame.camera_motion, 1.0);
        if old.w > 0.0 {
            let uv = old.xy / old.w * vec2<f32>(0.5, -0.5) + 0.5;
            let motion = length(uv - input.uv);
            if min(uv.x, uv.y) > 0.0 && max(uv.x, uv.y) < 1.0 && motion < 0.046 {
                let prior = textureSampleLevel(indirect_view_previous, linear_sampler, uv, 0.0);
                if prior.a >= 0.47 {
                    let tolerance = vec4<f32>(0.034, 0.034, 0.034, 0.118);
                    let history_weight = 0.76 * coverage * (1.0 - smoothstep(0.003, 0.046, motion));
                    result = mix(result, clamp(prior, result - tolerance, result + tolerance), history_weight);
                }
            }
        }
    }
    return result;
}
