// Eclipse's fifth-power transmission curve on the sky-scattering estimate.
fn sky_scatter_depth(value: f32) -> f32 {
    let complement = 1.0 - value * value * value * sqrt(value);
    let square = complement * complement;
    return 1.0 - square * square * complement;
}

// Horizon's terrain buffer stores the shading normal when the material writes it.
// Reconstruct from the nearer depth neighbours on edges and on non-terrain draws.
fn post_normal(uv: vec2<f32>, depth: f32, point: vec3<f32>, surface: SurfaceData) -> vec3<f32> {
    if surface.present {
        return surface.normal;
    }
    let step = 1.0 / frame.resolution;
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
    let limit = select(3.8, 13.5, end_light);
    let thickness = select(0.29, 0.80, end_light);
    let origin = point + normal * 0.055;
    let start = frame.projection * (frame.view * vec4<f32>(origin, 1.0));
    let step = frame.projection * (frame.view * vec4<f32>(direction, 0.0));
    var hit = 0.0;
    for (var i = 0u; i < 7u; i += 1u) {
        let t = (f32(i) + 1.0) / 7.0;
        let distance = 0.08 + t * t * limit;
        let clip = start + step * distance;
        if clip.w <= 0.0 {
            break;
        }
        let uv = clip.xy / clip.w * vec2<f32>(0.5, -0.5) + 0.5;
        let edge = min(min(uv.x, uv.y), 1.0 - max(uv.x, uv.y));
        if edge <= 0.002 {
            break;
        }
        let depth = depth_at(uv);
        if depth > clip.z / clip.w {
            let sample = view_position(uv, depth);
            let gap = length(origin + direction * distance) - length(sample);
            let blocker = smoothstep(0.025, 0.12, gap) * (1.0 - smoothstep(thickness, thickness + 0.45, gap));
            hit = max(hit, blocker * (1.0 - t * 0.44) * smoothstep(0.002, 0.026, edge));
            if hit > 0.88 {
                break;
            }
        }
    }
    return hit * smoothstep(0.06, 0.38, facing);
}

// Eclipse composite1.fsh, SSRT_Shadows. A line in clip space keeps
// reversed depth linear along the projected ray. The normalised depth
// difference below is the ratio of the two linear depths, so the loop
// needs no per-sample world-space reconstruction.
fn eclipse_sun_contact(point: vec3<f32>, normal: vec3<f32>, sun: vec3<f32>,
                       scatter: bool, noise: f32) -> vec2<f32> {
    let facing = dot(normal, sun);
    if facing <= 0.06 && !scatter {
        return vec2<f32>(0.0);
    }
    let origin = point + normal * select(0.0, 0.014, facing > 0.06);
    let start = frame.projection * (frame.view * vec4<f32>(origin, 1.0));
    let axis = frame.projection * (frame.view * vec4<f32>(sun, 0.0));
    let near = max(0.001, abs(frame.projection[3].z) / max(0.01, 1.0 + frame.projection[2].z));
    let far = max(4.0 * frame.far, 1.0);
    let reach = min(far * 1.73205, (start.w - near) / max(0.00001, -axis.w));
    if reach <= 0.0 {
        return vec2<f32>(0.0);
    }
    let finish = start + axis * reach;
    let scale = vec3<f32>(0.5, -0.5, 1.0);
    let base = start.xyz / start.w * scale + vec3<f32>(0.5, 0.5, 0.0);
    let delta = (finish.xyz / max(near, finish.w) - start.xyz / start.w) * scale;
    let taps = select(select(7u, 11u, ambient_detail > 0u), 16u, ambient_detail >= 2u);
    let stride = 16.0 / f32(taps);
    let step = delta * ((0.003 * stride) / max(max(abs(delta.x), abs(delta.y)), 0.2));
    let depth_scale = (2.0 * near) / (far - near);
    let thickness = 1.0 / (1.0 + 32.0 * depth_scale / (base.z + depth_scale));
    var p = base + step * (0.30 + noise);
    var blocked = 0.0;
    var scatter_depth = 0.0;
    for (var i = 0u; i < taps; i++) {
        if any(p.xy <= vec2<f32>(0.0)) || any(p.xy >= vec2<f32>(1.0)) || p.z <= 0.0 {
            break;
        }
        let d = textureLoad(scene_depth, vec2<i32>(p.xy * frame.resolution), 0);
        if d > p.z {
            let gap = (d - p.z) / (d + depth_scale);
            if gap > 0.001 && gap < 0.035 / (1.0 + depth_scale / (p.z + depth_scale)) {
                blocked = 1.0;
                if !scatter {
                    break;
                }
            }
            scatter_depth += select(0.0, 1.0, gap < thickness);
        }
        p += step;
    }
    // For a thin leaf the directly transmitted fraction is 0.5 * 0.7
    // out of 0.5 + 0.5 * 0.7. Screen-space blocking only affects that part.
    let depth = scatter_depth * (1.0 + length(point) / 150.0) / f32(taps);
    return vec2<f32>(blocked, (7.0 / 17.0) * (1.0 - exp(-7.0 * depth)));
}

// Deferred reflections for wet blocks and LabPBR. The material provides
// the off-screen sky and light source. Only replace them at a confirmed hit.
fn block_reflection(point: vec3<f32>, normal: vec3<f32>, smoothness: f32) -> vec4<f32> {
    let direction = reflect(unit(point), normal);
    let origin = point + 0.035 * normal;
    let start = frame.projection * (frame.view * vec4<f32>(origin, 1.0));
    let axis = frame.projection * (frame.view * vec4<f32>(direction, 0.0));
    let length_limit = 48.0;
    let reach = min(length_limit, (start.w - 0.08) / max(0.0001, -axis.w));
    if reach <= 0.10 || dot(direction, normal) < 0.001 {
        return vec4<f32>(0.0);
    }
    let end = start + axis * reach;
    let scale = vec3<f32>(0.5, -0.5, 1.0);
    let base = start.xyz / start.w * scale + vec3<f32>(0.5, 0.5, 0.0);
    let delta = (end.xyz / end.w - start.xyz / start.w) * scale;
    let remaining = select(base.xy, 1.0 - base.xy, delta.xy > vec2<f32>(0.0));
    let edges = remaining / max(abs(delta.xy), vec2<f32>(0.00001));
    let segment = delta * saturate(min(edges.x, edges.y));
    let span = length(segment.xy * frame.resolution);
    if span < 4.0 {
        return vec4<f32>(0.0);
    }

    // March in projected space. Perspective depth is linear along the
    // segment, avoiding a matrix multiply and a division at every step.
    let count = clamp(ceil(span * 0.055), 4.0, select(12.0, 18.0, smoothness > 0.77));
    var lower = 0.0;
    for (var i = 1u; i <= 18u; i++) {
        if f32(i) > count {
            break;
        }
        let t = f32(i) / count;
        let f = t * (0.45 + 0.55 * t);
        let p = base + segment * f;
        if depth_at(p.xy) <= p.z * 1.0015 + 0.000004 {
            lower = f;
            continue;
        }
        var upper = f;
        for (var refine = 0u; refine < 4u; refine++) {
            let mid = (lower + upper) * 0.5;
            let q = base + segment * mid;
            if depth_at(q.xy) > q.z {
                upper = mid;
            } else {
                lower = mid;
            }
        }
        let hit = base + segment * upper;
        let depth = depth_at(hit.xy);
        if depth <= 0.0 || hit.z <= 0.0 {
            break;
        }
        let surface = view_position(hit.xy, depth);
        let along_ray = view_position(hit.xy, hit.z);
        let distance = length(along_ray - origin);
        let gap = length(surface - along_ray);
        let thickness = min(1.75, 0.14 + distance * 0.055);
        let border = min(min(hit.x, hit.y), 1.0 - max(hit.x, hit.y));
        let confidence = smoothstep(0.005, 0.045, border) * (1.0 - smoothstep(0.25 * thickness, thickness, gap))
            * smoothstep(0.06, 0.32, distance) * (1.0 - smoothstep(32.0, length_limit, distance))
            * smoothstep(4.0, 12.0, span);
        if confidence < 0.01 {
            break;
        }
        var color = textureSampleLevel(scene_color, linear_sampler, hit.xy, 0.0).rgb;
        // A rough lobe widens with travel. Keep polished blocks sharp.
        let roughness = (1.0 - smoothness) * (1.0 - smoothness);
        let radius = min(5.0, roughness * distance * 2.2);
        if radius > 0.50 {
            let du = vec2<f32>(radius / frame.resolution.x, 0.0);
            let dv = vec2<f32>(0.0, radius / frame.resolution.y);
            let a = textureSampleLevel(scene_color, linear_sampler, hit.xy + du, 0.0).rgb;
            let b = textureSampleLevel(scene_color, linear_sampler, hit.xy - du, 0.0).rgb;
            let c = textureSampleLevel(scene_color, linear_sampler, hit.xy + dv, 0.0).rgb;
            let d = textureSampleLevel(scene_color, linear_sampler, hit.xy - dv, 0.0).rgb;
            color = mix(color, 0.25 * (a + b + c + d), smoothstep(0.50, 1.50, radius) * 0.75);
        }
        return vec4<f32>(min(color, vec3<f32>(8.0)), confidence);
    }
    return vec4<f32>(0.0);
}

fn post(input: PostInput) -> vec4<f32> {
    if input.depth <= 0.0 || (ambient_strength <= 0.0 && !screen_contact && bounce_strength <= 0.0 && !camera_torch) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    // This pass runs at half resolution. Snap the receiver and every tap to
    // the same full-resolution depth texels that depth_at actually reads.
    let pixel = clamp(vec2<i32>(input.uv * frame.resolution), vec2<i32>(0), vec2<i32>(frame.resolution) - 1);
    let center = (vec2<f32>(pixel) + 0.5) / frame.resolution;
    let point = view_position(center, input.depth);
    let dist = length(point);
    let range = max(56.0, frame.render_distance * 0.62);
    if dist >= range {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let focal = abs(frame.projection[1].y) * frame.resolution.y * 0.5;
    let pixels_per_block = focal / max(1.2, dist);
    let distance_fade = 1.0 - smoothstep(range * 0.68, range, dist);
    var source = eclipse_sun_direction();
    if frame.dimension == 0 && source.y <= 0.0 {
        source = eclipse_orbit(eclipse_mode).moon;
    }
    let end_light = frame.dimension == 1;
    let sun_contact = frame.dimension == 0 && source.y > 0.04 && frame.eye_in == 0u && frame.rain < 0.85;
    let torch_fade = select(0.0, 1.0 - smoothstep(torch_reach * 0.6, torch_reach, dist), camera_torch);
    let surface = surface_at(pixel);
    let near_water_plane = frame.has_reflection == 1u
        && abs(point.y + frame.camera_position.y - frame.water_plane) < 0.2;
    if !surface.present && (frame.eye_in == 1u || near_water_plane) {
        // The water interface has its own absorption and shadow evaluation.
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }

    // See eclipse_surface_light in material.wgsl. Only the direct diffuse
    // component receives contact shadows. Emission remains visible in shade.
    let mirror = surface.data < 0.0;
    let mask = select(0u, bitcast<u32>(abs(surface.data)) - 0x10000000u, surface.data != 0.0);
    let shares = unpack4x8unorm(mask);
    let direct_share = select(0.44, shares.x, surface.present);
    let sky_share = shares.y;
    let lower = f32((mask >> 16u) & 15u) / 15.0;
    let upper_bits = f32((mask >> 20u) & 15u) / 15.0;
    let emission_share = select(lower, 0.0, mirror);
    let scatter_share = select(upper_bits, 0.0, mirror);
    let sky_scatter = scatter_share * f32((mask >> 24u) & 7u) / 7.0;
    let ambient = select(0.0, smoothstep(2.0, 5.0, pixels_per_block) * distance_fade,
        ambient_strength > 0.0 || bounce_strength > 0.0);
    // A foreground branch also hides part of the bright sky behind it.
    // Keep half of the diffuse sky term independent of the contact ray.
    let contact_scatter = scatter_share - 0.5 * sky_scatter;
    let scatter_contact = sun_contact && contact_scatter > 0.01;
    let contact_fade = select(0.0, smoothstep(2.6, 5.2, select(0.67, 1.08, end_light) * pixels_per_block) * distance_fade,
        screen_contact && (end_light || sun_contact) && (direct_share > 0.009 || scatter_contact));
    let reflection_fade = select(0.0, 1.0 - smoothstep(28.0, 45.0, dist), mirror && bounce_strength > 0.0);
    let coverage = max(max(ambient, reflection_fade), max(contact_fade, torch_fade));
    if coverage <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let normal = post_normal(center, input.depth, point, surface);
    let taps = select(select(7u, 11u, ambient_detail > 0u), 21u, ambient_detail >= 2u);
    var occ = 0.0;
    var surround = 0.0;
    let sky_back = saturate(-dot(normal, point) / max(0.001, dist));
    var bounce = vec3<f32>(0.0);
    let cycles = f32(frame.frame_index % 8u) * 0.61803399;
    let noise = fract(52.9829189 * fract(dot(floor(input.pixel), vec2<f32>(0.06711056, 0.00583715))) + cycles);
    if ambient > 0.0 {
        // Eclipse composite.fsh uses CleanSample: linear radial spacing
        // and a 2.26*pi turn per sample. Rotate the axis by recurrence.
        let falloff = saturate(1.0 - dist / 50.0);
        let distance_scale = 40.0 - 30.0 * falloff * falloff;
        let inv_radius_squared = distance_scale / max(0.003, dist * dist);
        let start = 0.897 * noise;
        let angle = start * (2.26 * PI);
        var axis = vec2<f32>(cos(angle), sin(angle));
        let step = frame.resolution.x / (distance_scale * (f32(taps - 1u) + start));
        let bounds = vec2<i32>(frame.resolution);
        for (var i = 0u; i < taps; i += 1u) {
            let offset = vec2<i32>(round(axis * ((f32(i) + start) * step)));
            axis = axis * 0.684547106 + vec2<f32>(-0.728968627, 0.728968627) * axis.yx;
            let tap_pixel = pixel + offset;
            if any(tap_pixel < vec2<i32>(0)) || any(tap_pixel >= bounds) {
                continue;
            }
            let depth = textureLoad(scene_depth, tap_pixel, 0);
            if depth <= 0.0 {
                surround += 0.25 * saturate(sky_back - occ / f32(i + 1u));
                continue;
            }
            let uv = (vec2<f32>(tap_pixel) + 0.5) / frame.resolution;
            let delta = view_position(uv, depth) - point;
            let dist2 = dot(delta, delta);
            let attenuation = max(1.0 - dist2 * inv_radius_squared, 0.0);
            let inv_length = inverseSqrt(max(1e-5, dist2));
            let cosine = dot(normal, delta) * inv_length;
            let weight = max(0.0, cosine - (1.0 - saturate(cosine * 25.0))) * attenuation;
            occ += weight;
            if sky_scatter > 0.0 && dist2 > 1e-5 {
                // Eclipse estimates the open hemisphere using the very same
                // offsets as ambient occlusion. A neighbour seen through a
                // leaf transmits more skylight than one above the leaf.
                let average = occ / f32(i + 1u);
                surround += 0.25 * saturate(-cosine - average)
                    + (-delta.y * inv_length - average) * attenuation;
            }
            if bounce_strength > 0.0 && weight > 0.12 {
                let color = textureLoad(scene_color, tap_pixel, 0).rgb;
                bounce += min(color, vec3<f32>(2.0)) * weight;
            }
        }
    }

    var contact = vec2<f32>(0.0);
    if contact_fade > 0.0 {
        if end_light {
            let direction = unit(END_LIGHT - frame.camera_position - point);
            contact.x = contact_occlusion(point, normal, direction, true);
        } else {
            contact = eclipse_sun_contact(point, normal, source, scatter_contact, noise);
        }
    }
    // composite1.fsh applies the fourth power to indirect light, 70% of
    // that falloff to sunlight and an extra sky-dome clamp on upward faces.
    let obstruction = saturate(occ * ambient_strength * ambient / f32(taps));
    let open = 1.0 - obstruction;
    let ao = open * open * open * open;
    let upper = 1.0 - sqrt(obstruction);
    let factor = upper * upper;
    let ceiling = select(factor, factor * factor, frame.dimension == 0);
    let susceptible = saturate(1.0 - emission_share - scatter_share - 0.3 * direct_share);
    let dome_drop = ao * sky_share * (1.0 - ceiling);
    let direct_blocked = direct_share * (0.30 + 0.70 * ao) * contact.x;
    let blocked = (direct_blocked + contact_scatter * contact.y) * contact_fade;
    var visibility = max(0.075, 1.0 - (1.0 - ao) * susceptible - dome_drop - blocked);
    if sky_scatter > 0.0 && ambient > 0.0 {
        let sky = f32((mask >> 27u) & 7u) / 7.0;
        let base = 0.5 * sky * sky;
        let sample = saturate(base + surround / f32(taps));
        let initial = sky_scatter_depth(base);
        let multiplier = (sky_scatter_depth(sample) - initial) / max(0.025, initial);
        visibility = max(0.075, visibility + sky_scatter * ambient * clamp(multiplier, -1.0, 2.0));
    }
    var reflected = bounce * (bounce_strength * ambient * (1.0 - emission_share) / f32(taps));
    if any(reflected > vec3<f32>(0.0)) {
        // Approximate the receiver's tint from its radiance rather than
        // pasting the neighbour's colour over the top of dark surfaces.
        let receiver = textureLoad(scene_color, pixel, 0).rgb;
        let hue = receiver * inverseSqrt(max(0.001, dot(receiver, LUMA)));
        reflected *= min(1.50 * hue, vec3<f32>(1.0));
    }
    if reflection_fade > 0.0 {
        let hit = block_reflection(point, normal, surface.smoothness);
        let confidence = hit.a * reflection_fade;
        visibility *= 1.0 - upper_bits * confidence;
        reflected += hit.rgb * (lower * lower * confidence);
    }
    if torch_fade > 0.0 {
        let shifted = (frame.view * vec4<f32>(point, 0.0)).xyz + vec3<f32>(-0.25, 0.20, 0.0);
        let cone = shifted.xy / max(0.0001, -shifted.z - 0.5);
        let radial = dot(cone, cone) * 4.0;
        if radial < 1.0 {
            let to_lamp = unit(-(frame.view_inverse * vec4<f32>(shifted, 0.0)).xyz);
            let diffuse = saturate(dot(normal, to_lamp));
            let attenuation = exp(-10.0 * length(shifted) / torch_reach);
            let lens = textureSampleLevel(cloud_noise, cloud_noise_sampler, cone * 0.2 + 0.1, 0.0).b;
            let ring = radial * 2.0 - 0.5;
            let profile = (1.0 - radial) * (1.0 - radial) * (ring * ring + 0.2 * lens) * 10.0;
            let shadow = contact_occlusion(point, normal, to_lamp, false);
            let surface_color = textureLoad(scene_color, pixel, 0).rgb;
            let lamp_color = mix(vec3<f32>(0.18), min(2.2 * surface_color, vec3<f32>(0.75)), 0.60);
            reflected += vec3<f32>(1.0, 0.90, 0.80) * lamp_color * (1.0 - 0.95 * shadow)
                * (profile * diffuse * torch_fade * attenuation);
        }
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
                if prior.a > 0.05 {
                    let tolerance = vec4<f32>(0.020, 0.020, 0.020, 0.18);
                    let history_weight = 0.83 * coverage * (1.0 - smoothstep(0.003, 0.046, motion));
                    result = mix(result, clamp(prior, result - tolerance, result + tolerance), history_weight);
                }
            }
        }
    }
    return result;
}
