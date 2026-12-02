const WATER_IOR = 1.333;

struct LiquidDepth {
    uv: vec2<f32>,
    pixel: vec2<i32>,
    depth: f32,
    position: vec3<f32>,
    confidence: f32,
}

struct LiquidReflection {
    light: vec3<f32>,
    weight: f32,
    distance: f32,
}

struct LiquidInterface {
    transmission: vec3<f32>,
    fresnel: f32,
    discriminant: f32,
}

fn liquid_screen(clip: vec4<f32>) -> vec2<f32> {
    return 0.5 + clip.xy * vec2<f32>(0.5, -0.5) / max(clip.w, 0.0001);
}

fn liquid_pixel(uv: vec2<f32>, size: vec2<i32>) -> vec2<i32> {
    return clamp(vec2<i32>(uv * vec2<f32>(size)), vec2<i32>(0), size - 1);
}

fn liquid_opaque_color(uv: vec2<f32>, size: vec2<i32>) -> vec3<f32> {
    // The opaque snapshot is bound as an unfilterable texture on shader API 0.2.
    // Straight-through texels need one load. Shifted UVs need a bilinear footprint.
    let pixel = uv * vec2<f32>(size) - 0.5;
    let nearest = round(pixel);
    if all(abs(pixel - nearest) < vec2<f32>(0.025)) {
        let cell = clamp(vec2<i32>(nearest), vec2<i32>(0), size - 1);
        return textureLoad(opaque_color, cell, 0).rgb;
    }
    let corner = vec2<i32>(floor(pixel));
    let top_left = clamp(corner, vec2<i32>(0), size - 1);
    let bottom_right = clamp(corner + 1, vec2<i32>(0), size - 1);
    let tl = textureLoad(opaque_color, top_left, 0).rgb;
    let tr = textureLoad(opaque_color, vec2<i32>(bottom_right.x, top_left.y), 0).rgb;
    let bl = textureLoad(opaque_color, vec2<i32>(top_left.x, bottom_right.y), 0).rgb;
    let br = textureLoad(opaque_color, bottom_right, 0).rgb;
    let blend = fract(pixel);
    return mix(mix(tl, tr, blend.x), mix(bl, br, blend.x), blend.y);
}

fn liquid_view_position(uv: vec2<f32>, depth: f32) -> vec3<f32> {
    let ndc = (uv * 2.0 - 1.0) * vec2<f32>(1.0, -1.0);
    let view_position_h = frame.projection_inverse * vec4<f32>(ndc, depth, 1.0);
    return view_position_h.xyz / max(view_position_h.w, 0.00001);
}

fn liquid_read_depth(uv: vec2<f32>, size: vec2<i32>) -> LiquidDepth {
    let pixel = liquid_pixel(uv, size);
    let depth = textureLoad(opaque_depth, pixel, 0);
    let sample_uv = (vec2<f32>(pixel) + 0.5) / vec2<f32>(size);
    return LiquidDepth(uv, pixel, depth, liquid_view_position(sample_uv, depth), 1.0);
}

fn liquid_interface(direction: vec3<f32>, normal: vec3<f32>, eta: f32) -> LiquidInterface {
    let c_in = saturate(-dot(direction, normal));
    let discriminant = 1.0 - eta * eta * (1.0 - c_in * c_in);
    if discriminant <= 0.0 {
        return LiquidInterface(vec3<f32>(0.0), 1.0, discriminant);
    }
    let c_out = sqrt(discriminant);
    let rs = (eta * c_in - c_out) / max(eta * c_in + c_out, 0.0001);
    let rp = (c_in - eta * c_out) / max(c_in + eta * c_out, 0.0001);
    let bent = eta * direction + (eta * c_in - c_out) * normal;
    return LiquidInterface(bent, 0.5 * (rs * rs + rp * rp), discriminant);
}

fn liquid_refraction(input: MaterialInput, size: vec2<i32>, surface: vec3<f32>, outgoing: vec3<f32>, flat: vec3<f32>, limit: f32, submerged: bool) -> LiquidDepth {
    let straight = liquid_read_depth(input.screen, size);
    let bend = outgoing - flat;
    if dot(bend, bend) < 0.000008 {
        return straight;
    }
    let background_z = select(max(0.0, surface.z - straight.position.z), limit, straight.depth <= 0.0);
    let travel = min(limit, background_z / max(-outgoing.z, 0.20));
    if travel <= 0.015 {
        return straight;
    }

    // Project only the distortion relative to a flat interface. It keeps pools
    // and panes visually stable at the viewport edge without suppressing wave refraction.
    let projection_base = frame.projection * vec4<f32>(surface + flat * travel, 1.0);
    let projection_bent = frame.projection * vec4<f32>(surface + outgoing * travel, 1.0);
    let shift = liquid_screen(projection_bent) - liquid_screen(projection_base);
    var offset = clamp(shift, vec2<f32>(-0.09), vec2<f32>(0.09));
    if submerged {
        // Projected shifts grow rapidly near internal reflection. Compress them without
        // flattening either component at a fixed UV cutoff.
        let edge = min(min(input.screen.x, input.screen.y), 1.0 - max(input.screen.x, input.screen.y));
        offset = shift * inverseSqrt(1.0 + dot(shift, shift) / (0.065 * 0.065));
        offset *= smoothstep(0.004, 0.071, edge);
    }
    if water_smudge > 0.001 {
        let pixel = vec2<f32>(straight.pixel);
        let blur = vec2<f32>(hash21(pixel + 5.3), hash21(pixel + 21.6)) - 0.5;
        offset += blur * water_smudge * min(3.0, length(offset * vec2<f32>(size)) * 0.35) / vec2<f32>(size);
    }
    let uv = input.screen + offset;
    if projection_bent.w <= 0.0 || any(uv <= vec2<f32>(0.002)) || any(uv >= vec2<f32>(0.998)) {
        return straight;
    }

    var warped = liquid_read_depth(uv, size);
    // Reject samples in front of the water or on the dry side of its flat plane.
    // Otherwise the shore and foreground geometry bleed through the waves.
    let view_normal = (frame.view * vec4<f32>(input.normal, 0.0)).xyz;
    if warped.depth > 0.0 {
        let behind = surface.z - warped.position.z;
        let dry_side = dot(warped.position - surface, view_normal);
        if behind <= -0.04 || dry_side > 0.36 {
            return straight;
        }
        if submerged {
            warped.confidence = smoothstep(-0.04, 0.09, behind) * (1.0 - smoothstep(0.06, 0.36, dry_side));
        }
    }
    return warped;
}

fn liquid_transmitted_color(center: LiquidDepth, source: vec2<f32>, size: vec2<i32>) -> vec3<f32> {
    let color = liquid_opaque_color(center.uv, size);
    if water_dispersion <= 0.001 || center.depth <= 0.0 {
        return color;
    }
    let distortion = vec2<f32>(center.pixel - liquid_pixel(source, size));
    if dot(distortion, distortion) < 9.0 {
        return color;
    }
    // The blue channel bends a little farther, and the red channel a little less.
    let dispersion = clamp(distortion * (0.12 * water_dispersion), vec2<f32>(-2.5), vec2<f32>(2.5));
    let shift = vec2<i32>(round(dispersion));
    if all(shift == vec2<i32>(0)) {
        return color;
    }
    let red = clamp(center.pixel - shift, vec2<i32>(0), size - 1);
    let blue = clamp(center.pixel + shift, vec2<i32>(0), size - 1);
    let near_limit = center.depth + max(0.00004, 0.085 * center.depth);
    if max(textureLoad(opaque_depth, red, 0), textureLoad(opaque_depth, blue, 0)) > near_limit {
        return color;
    }
    return vec3<f32>(
        textureLoad(opaque_color, red, 0).r,
        color.g,
        textureLoad(opaque_color, blue, 0).b);
}

fn liquid_hit_stability(hit: LiquidDepth, size: vec2<i32>) -> f32 {
    let origin = hit.pixel;
    let west = textureLoad(opaque_depth, max(origin - vec2<i32>(1, 0), vec2<i32>(0)), 0);
    let east = textureLoad(opaque_depth, min(origin + vec2<i32>(1, 0), size - 1), 0);
    let north = textureLoad(opaque_depth, max(origin - vec2<i32>(0, 1), vec2<i32>(0)), 0);
    let south = textureLoad(opaque_depth, min(origin + vec2<i32>(0, 1), size - 1), 0);
    let closest = max(hit.depth, max(max(west, east), max(north, south)));
    let farthest = min(hit.depth, min(min(west, east), min(north, south)));
    let discontinuity = (closest - farthest) / max(closest, 0.00002);
    return 1.0 - smoothstep(0.025, 0.12, discontinuity);
}

fn liquid_submerged_hit(hit: LiquidDepth, size: vec2<i32>) -> vec4<f32> {
    let pixel = hit.uv * vec2<f32>(size) - 0.5;
    let cell = vec2<i32>(floor(pixel));
    let fraction = fract(pixel);
    var color = vec3<f32>(0.0);
    var total = 0.0;
    for (var i = 0u; i < 4u; i += 1u) {
        let offset = vec2<i32>(i32(i & 1u), i32(i >> 1u));
        let corner = clamp(cell + offset, vec2<i32>(0), size - 1);
        let depth = textureLoad(opaque_depth, corner, 0);
        let gap = abs(depth - hit.depth) / max(hit.depth, 0.00002);
        let blend = select(1.0 - fraction, fraction, offset == vec2<i32>(1));
        let weight = blend.x * blend.y * (1.0 - smoothstep(0.018, 0.12, gap));
        color += textureLoad(opaque_color, corner, 0).rgb * weight;
        total += weight;
    }
    return vec4<f32>(color / max(total, 0.0001), smoothstep(0.22, 1.0, total));
}

fn liquid_ssr(start_view: vec3<f32>, direction: vec3<f32>, size: vec2<i32>, submerged: bool) -> LiquidReflection {
    let empty = LiquidReflection(vec3<f32>(0.0), 0.0, 0.0);
    let limit = select(64.0, 40.0, submerged);
    let touch_near = (-0.08 - start_view.z) / max(direction.z, 0.0001);
    let distance = select(limit, min(limit, touch_near), direction.z > 0.0);
    if distance <= 0.09 {
        return empty;
    }
    let from_clip = frame.projection * vec4<f32>(start_view, 1.0);
    let to_clip = frame.projection * vec4<f32>(start_view + direction * distance, 1.0);
    if from_clip.w <= 0.0 || to_clip.w <= 0.0 {
        return empty;
    }
    let start_uv = liquid_screen(from_clip);
    let end_uv = liquid_screen(to_clip);
    let move_uv = end_uv - start_uv;
    let edge_uv = select(vec2<f32>(0.003), vec2<f32>(0.997), move_uv > vec2<f32>(0.0));
    let safe_axis = select(vec2<f32>(-0.00001), vec2<f32>(0.00001), move_uv > vec2<f32>(0.0));
    let edge_t = (edge_uv - start_uv) / select(safe_axis, move_uv, abs(move_uv) >= vec2<f32>(0.00001));
    let reach = clamp(min(edge_t.x, edge_t.y), 0.0, 1.0);
    let spread = length(move_uv * reach * vec2<f32>(size));
    if spread < 5.0 {
        return empty;
    }

    // The screen-space segment interpolates projected depth directly. Dense samples
    // near the start keep near shore reflections while the far part is bounded to 64 blocks.
    let z_start = from_clip.z / from_clip.w;
    let z_end = to_clip.z / to_clip.w;
    let step_size = min(8.0, max(3.0, ceil(spread * 0.03125)));
    var before = min(0.25, 2.1 / spread) * reach;
    for (var i = 1u; i <= 8u; i += 1u) {
        if f32(i) > step_size {
            break;
        }
        let fraction = f32(i) / step_size;
        let after = reach * mix(fraction, fraction * fraction, 0.66);
        let probe = start_uv + move_uv * after;
        let scene_z = textureLoad(opaque_depth, liquid_pixel(probe, size), 0);
        let ray_z = mix(z_start, z_end, after);
        if scene_z <= ray_z + max(0.000006, ray_z * 0.002) {
            before = after;
            continue;
        }

        var low = before;
        var high = after;
        for (var refine = 0u; refine < 3u; refine += 1u) {
            let mid = (low + high) * 0.5;
            let mid_z = textureLoad(opaque_depth, liquid_pixel(start_uv + move_uv * mid, size), 0);
            if mid_z > mix(z_start, z_end, mid) {
                high = mid;
            } else {
                low = mid;
            }
        }
        let hit_uv = start_uv + move_uv * high;
        let scene_hit = liquid_read_depth(hit_uv, size);
        let ray_position = liquid_view_position(hit_uv, mix(z_start, z_end, high));
        let ray_distance = length(ray_position - start_view);
        let separation = length(scene_hit.position - ray_position);
        let thickness = min(2.0, 0.22 + ray_distance * 0.040);
        let edge_weight = smoothstep(0.0, 0.11, min(0.5 - abs(hit_uv.x - 0.5), 0.5 - abs(hit_uv.y - 0.5)));
        let confidence = (1.0 - smoothstep(thickness * 0.24, thickness, separation)) * edge_weight
            * smoothstep(0.09, 0.55, ray_distance) * (1.0 - smoothstep(limit * 0.6875, limit, ray_distance));
        if confidence > 0.015 && scene_hit.depth > 0.0 {
            if submerged {
                let sample = liquid_submerged_hit(scene_hit, size);
                return LiquidReflection(sample.rgb, confidence * sample.a * smoothstep(5.0, 15.0, spread), ray_distance);
            }
            let stable = confidence * liquid_hit_stability(scene_hit, size);
            if stable > 0.015 {
                return LiquidReflection(liquid_opaque_color(hit_uv, size), stable, ray_distance);
            }
        }
        // A foreground silhouette can terminate the visible ray; a hit beyond it cannot be certified.
        return empty;
    }
    return empty;
}

fn liquid_environment(direction: vec3<f32>, orbit: EclipseOrbit, sky_light: f32, submerged: bool) -> vec3<f32> {
    if submerged {
        return vec3<f32>(0.003, 0.024, 0.046) * (0.28 + 0.72 * sky_light);
    }
    if frame.dimension == 0 {
        return eclipse_atmosphere(direction, orbit) * (0.10 + 0.90 * sky_light);
    }
    if frame.dimension == 1 {
        return end_air(direction);
    }
    return frame.fog_color;
}

fn water_low_sun(elevation: f32) -> f32 {
    return smoothstep(-0.05, 0.03, elevation) * (1.0 - smoothstep(0.18, 0.62, elevation));
}

fn water_reflected_sky(world: vec3<f32>, ray: vec3<f32>, orbit: EclipseOrbit, sky_light: f32) -> vec3<f32> {
    var color = eclipse_atmosphere(ray, orbit) + eclipse_sun_aureole(ray, orbit);
    if clouds_on && ray.y > 0.008 {
        let clip = frame.projection * frame.view * vec4<f32>(ray, 0.0);
        let uv = liquid_screen(clip);
        let border = min(min(uv.x, uv.y), 1.0 - max(uv.x, uv.y));
        var cloud = vec4<f32>(0.0);
        let screen_weight = select(0.0, smoothstep(0.005, 0.06, border), clip.w > 0.0);
        if screen_weight < 0.995 {
            cloud = eclipse_cloud_reflection(world, ray, orbit);
        }
        if screen_weight > 0.0 {
            let screen_cloud = textureSampleLevel(cloud_view, reflection_sampler, cloud_texture_uv(uv), 0.0);
            cloud = mix(cloud, screen_cloud, screen_weight);
        }
        color = color * (1.0 - cloud.a) + cloud.rgb;
    }
    let sun = frame.sun_direction;
    let low_sun = water_low_sun(sun.y);
    let toward_sun = smoothstep(0.71, 0.99, dot(ray, sun));
    // Near sunrise most of the hemisphere remains dark apart from the aureole
    // and backlit clouds. Preserve that contrast through the Fresnel layer.
    let dawn_reflection = mix(vec3<f32>(0.30, 0.34, 0.29), vec3<f32>(1.0, 0.88, 0.56), toward_sun);
    return color * mix(vec3<f32>(1.0), dawn_reflection, low_sun) * (0.025 + 0.975 * sky_light);
}

fn water_mirror_sky_mask(color: vec3<f32>) -> f32 {
    // The mirror only exposes color. In display space its unoccluded gradient
    // lies between the engine's fog and sky colors.
    let encoded = sqrt(max(color, vec3<f32>(0.0)));
    let sky = sqrt(max(frame.sky_color, vec3<f32>(0.0)));
    let fog = sqrt(max(frame.fog_color, vec3<f32>(0.0)));
    let gradient = fog - sky;
    let closest = sky + gradient * saturate(dot(encoded - sky, gradient) / max(0.0001, dot(gradient, gradient)));
    return 1.0 - smoothstep(0.032, 0.135, length(encoded - closest));
}

fn liquid_reflection(input: MaterialInput, view_position: vec3<f32>, normal: vec3<f32>, reflected: vec3<f32>, gradient: vec2<f32>, fresnel: f32, orbit: EclipseOrbit, sky_light: f32, planar: bool, submerged: bool, size: vec2<i32>) -> vec3<f32> {
    let direction_view = (frame.view * vec4<f32>(reflected, 0.0)).xyz;
    let normal_view = (frame.view * vec4<f32>(normal, 0.0)).xyz;
    let planar_available = planar && frame.has_reflection == 1u && !submerged;
    var hit = LiquidReflection(vec3<f32>(0.0), 0.0, 0.0);
    let trace_range = select(112.0, 58.0, submerged);
    if water_mirror && fresnel > 0.045 && view_position.z > -trace_range {
        hit = liquid_ssr(view_position + normal_view * 0.045, direction_view, size, submerged);
        if hit.weight > 0.985 && !planar_available && !submerged {
            return hit.light;
        }
    }
    if submerged {
        let reflected_color = liquid_environment(reflected, orbit, sky_light, true);
        if hit.weight <= 0.0004 {
            return reflected_color;
        }
        let distance_fade = 1.0 - smoothstep(28.0, trace_range, -view_position.z);
        let horizon_fade = 0.34 + 0.66 * smoothstep(0.015, 0.22, abs(reflected.y));
        let water_transmission = exp(-WATER_ABSORPTION * hit.distance);
        let weight = hit.weight * distance_fade * horizon_fade;
        return reflected_color + (hit.light - reflected_color) * water_transmission * weight;
    }

    let world = input.position + frame.camera_position;
    var mirror_weight = 0.0;
    var mirror_color = vec3<f32>(0.0);
    if water_mirror && planar_available {
        let mirror_direction = reflected * vec3<f32>(1.0, -1.0, 1.0);
        let clip = frame.projection * frame.view * vec4<f32>(mirror_direction, 0.0);
        let displacement = liquid_screen(clip) - input.screen;
        let shift = displacement * inverseSqrt(1.0 + dot(displacement, displacement) / (0.10 * 0.10));
        let uv = input.screen + select(gradient * vec2<f32>(0.037, -0.047), shift, clip.w > 0.0);
        let edge = min(min(uv.x, uv.y), 1.0 - max(uv.x, uv.y));
        let height_match = 1.0 - smoothstep(0.23, 1.20, abs(world.y - frame.water_plane));
        mirror_weight = height_match * smoothstep(0.0, 0.07, edge) * 0.92;
        if mirror_weight > 0.005 {
            let planar_color = textureSampleLevel(reflection, reflection_sampler, uv, 0.0).rgb;
            if frame.dimension == 0 {
                mirror_weight *= 1.0 - water_mirror_sky_mask(planar_color);
            }
            // Horizon's mirror lights its geometry with vanilla daylight.
            // The near-horizon fill tracks the darker atmosphere of the shader.
            let dawn = water_low_sun(frame.sun_direction.y);
            let terrain_fill = mix(vec3<f32>(0.64), vec3<f32>(0.39, 0.43, 0.37), dawn);
            mirror_color = planar_color * terrain_fill * mix(1.0, 0.22, orbit.dimming);
        }
    }
    let hit_weight = hit.weight * mix(1.0, 0.68, mirror_weight);
    if hit_weight >= 0.99 {
        return hit.light;
    }
    var reflected_color = vec3<f32>(0.0);
    if frame.dimension == 0 && planar {
        reflected_color = water_reflected_sky(world, reflected, orbit, sky_light);
    } else {
        reflected_color = liquid_environment(reflected, orbit, sky_light, false);
    }
    reflected_color = mix(reflected_color, mirror_color, mirror_weight);
    return mix(reflected_color, hit.light, hit_weight);
}

fn water_glint(normal: vec3<f32>, eye: vec3<f32>, light: vec3<f32>, footprint: f32) -> f32 {
    let toward_light = saturate(dot(normal, light));
    let halfway = unit(light + eye);
    let alignment = saturate(dot(normal, halfway));
    let light_halfway = saturate(dot(light, halfway));
    // Eclipse's Schlick/GGX lobe, broadened by normals smaller than one pixel.
    let broad = 0.0082 + 0.0068 * frame.rain + 0.0085 * smoothstep(0.045, 0.70, footprint);
    let narrow = broad * 0.17;
    let alignment2 = alignment * alignment;
    let denominator = vec2<f32>(broad, narrow) * alignment2 + (1.0 - alignment2);
    let distribution = vec2<f32>(broad, narrow) / (PI * denominator * denominator);
    let fresnel = 0.0204 + 0.9796 * exp2((-5.55473 * light_halfway - 6.98316) * light_halfway);
    let smith = max(0.019, mix(0.25 * broad, 1.0, light_halfway * light_halfway));
    let response = dot(distribution, vec2<f32>(0.79, 0.21)) * fresnel * toward_light / smith;
    return response / (1.0 + 0.082 * response + 0.022 * max(0.0, response - 8.0));
}

fn water_wave_gradient(world: vec3<f32>, top: f32, distance: f32, footprint: f32) -> vec2<f32> {
    // The original overlays rotated, anisotropic noise slopes on long swells.
    // A finite difference of the shared texture supplies this detail only where visible.
    let base = waves(world.xz, frame.time, footprint);
    let fine_weight = (1.0 - smoothstep(26.0, 83.0, distance)) * top * (1.0 - smoothstep(0.30, 1.25, footprint));
    if fine_weight < 0.01 {
        return base;
    }
    let drift = frame.time * 0.021;
    let cell = world.xz * vec2<f32>(0.024, 0.058) + vec2<f32>(drift, -drift * 0.62);
    let step_uv = (0.31 + distance * 0.017) * vec2<f32>(0.024, 0.058);
    let middle = textureSampleLevel(cloud_noise, cloud_noise_sampler, cell, 0.0).b;
    let dx = textureSampleLevel(cloud_noise, cloud_noise_sampler, cell + vec2<f32>(step_uv.x, 0.0), 0.0).b - middle;
    let dz = textureSampleLevel(cloud_noise, cloud_noise_sampler, cell + vec2<f32>(0.0, step_uv.y), 0.0).b - middle;
    return base + vec2<f32>(dx, dz) * fine_weight * 0.15;
}

fn water_rotate_wave(position: vec2<f32>) -> vec2<f32> {
    let cosine = -0.73737;
    let sine = 0.67549;
    return vec2<f32>(cosine * position.x + sine * position.y, cosine * position.y - sine * position.x);
}

fn water_wave_difference(uv: vec2<f32>, axis: vec2<f32>) -> f32 {
    let rising = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv + axis, 0.0).b;
    let falling = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv - axis, 0.0).b;
    return rising - falling;
}

fn water_daylight_waves(world: vec3<f32>, top: f32, distance: f32, footprint: f32) -> vec2<f32> {
    let base = waves(world.xz, frame.time, footprint);
    let detail = top * (1.0 - smoothstep(0.075, 0.62, footprint)) * (1.0 - smoothstep(22.0, 82.0, distance));
    if detail <= 0.015 {
        return base * 0.56;
    }
    // Eclipse rotates three noise bands by the golden angle and stretches
    // them by 48:12, 12:48 and 32:32. Each pair resolves the principal slope.
    let patchiness = textureSampleLevel(cloud_noise, cloud_noise_sampler, world.xz / 600.0, 0.0).b;
    let roughness = pow(1.0 - pow(1.0 - patchiness, 2.5), 4.5);
    let span = max(mix(1.0, 0.15, roughness) + distance / 384.0, footprint * 1.35);
    let phase = vec2<f32>(frame.time * 0.035 + roughness * 0.5);
    let first = water_rotate_wave(world.xz);
    let second = water_rotate_wave(first);
    let third = water_rotate_wave(second);
    let slope_a = water_wave_difference(first / vec2<f32>(48.0, 12.0) + phase, vec2<f32>(0.0, span / 24.0));
    let slope_b = water_wave_difference(second / vec2<f32>(12.0, 48.0) + phase, vec2<f32>(span / 24.0, 0.0));
    let mid = third / 32.0 + phase - vec2<f32>(span / 64.0);
    let center = textureSampleLevel(cloud_noise, cloud_noise_sampler, mid, 0.0).b;
    let slope_c_x = textureSampleLevel(cloud_noise, cloud_noise_sampler, mid + vec2<f32>(span / 32.0, 0.0), 0.0).b - center;
    let slope_c_y = textureSampleLevel(cloud_noise, cloud_noise_sampler, mid + vec2<f32>(0.0, span / 32.0), 0.0).b - center;
    let noise = (vec2<f32>(-0.67549, -0.73737) * slope_a + vec2<f32>(0.08743, -0.99618) * slope_b) * 0.70
        + vec2<f32>(0.60845, 0.79360) * slope_c_x + vec2<f32>(-0.79360, 0.60845) * slope_c_y;
    return base * mix(0.56, 0.46, detail) + noise * (detail * max(roughness, 0.3) * 0.34 / span);
}

fn water_above_volume(through: vec3<f32>, water_path: f32, sky_light: f32, block_light: f32) -> vec3<f32> {
    let absorbance = exp(-WATER_ABSORPTION * water_path);
    let scatter = vec3<f32>(0.0191, 0.0124, 0.0124) / WATER_ABSORPTION;
    let ambient = vec3<f32>(0.058, 0.084, 0.069) * (0.13 + sky_light * (0.12 + daylight() * 0.87))
        + vec3<f32>(0.13, 0.064, 0.026) * block_light;
    return through * absorbance + ambient * scatter * (1.0 - absorbance);
}

fn water_surface(input: MaterialInput) -> Surface {
    let world = input.position + frame.camera_position;
    let top = abs(input.normal.y);
    let surface = (frame.view * vec4<f32>(input.position, 1.0)).xyz;
    let eye = unit(-input.position);
    let distance = length(input.position);
    let sky_light = smoothstep(0.47, 0.95, input.light.y);
    let orbit = eclipse_orbit(eclipse_mode);
    let submerged = frame.eye_in == 1u;
    let pixel_angle = 2.0 * abs(frame.projection_inverse[1].y) / max(frame.resolution.y, 1.0);
    let footprint = pixel_angle * distance / max(abs(dot(eye, input.normal)), 0.020);
    var slope = vec2<f32>(0.0);
    if submerged {
        slope = water_wave_gradient(world, top, distance, footprint);
    } else {
        slope = water_daylight_waves(world, top, distance, footprint);
    }
    if frame.rain > 0.002 && distance < 38.0 && footprint < 0.037 {
        let ripple = rain_rings(world.xz * 1.7, frame.time);
        let resolution = 1.0 - smoothstep(0.008, 0.037, footprint);
        slope += vec2<f32>(0.9, -0.55) * ripple * frame.rain * sky_light * 0.11
            * (1.0 - smoothstep(12.0, 38.0, distance)) * resolution;
    }

    let wave_offset = input.position.xz + (frame.camera_position.xz - wave_anchor(frame.camera_position.xz));
    let wave_uv = 0.5 + wave_offset / (vec2<f32>(WAVE_SIZE) * WAVE_CELL);
    let wet_plane = (frame.has_reflection == 1u && abs(world.y - frame.water_plane) <= 0.9) || (submerged && abs(input.position.y) <= 2.5);
    var wake_height = 0.0;
    if water_simulation && wet_plane && all(wave_uv > vec2<f32>(0.0)) && all(wave_uv < vec2<f32>(1.0)) {
        let wake = textureSampleLevel(wave_state, reflection_sampler, wave_uv, 0.0);
        let resolved = 1.0 - smoothstep(0.16, 0.58, footprint);
        slope -= wake.ba * 0.84 * resolved;
        wake_height = max(0.0, wake.r) * resolved;
    }
    slope *= water_wave_strength * top;
    let normal = unit(input.normal + vec3<f32>(slope.x, 0.0, slope.y) * select(1.0, -1.0, input.normal.y < 0.0));
    let eta = select(1.0 / WATER_IOR, WATER_IOR, submerged);
    let optical = liquid_interface(-eye, normal, eta);
    let reflected = reflect(-eye, normal);
    let size = vec2<i32>(textureDimensions(opaque_depth));
    var fresnel = optical.fresnel;
    if submerged {
        // Give the Snell window a soft edge over the unresolved waves while retaining
        // full internal reflection outside it.
        fresnel = 1.0 - (1.0 - fresnel) * smoothstep(0.0, 0.11, optical.discriminant);
    }
    let reflected_color = liquid_reflection(input, surface, normal, reflected, slope, fresnel, orbit, sky_light, top > 0.52, submerged, size);

    var transmitted_color = vec3<f32>(0.0);
    var depth_in_water = 8.0;
    if fresnel < 0.9999 {
        let flat = refract(-eye, input.normal, eta);
        let straight = select(-eye, flat, dot(flat, flat) > 0.01);
        let ray_view = (frame.view * vec4<f32>(optical.transmission, 0.0)).xyz;
        let flat_view = (frame.view * vec4<f32>(straight, 0.0)).xyz;
        let refracted = liquid_refraction(input, size, surface, ray_view, flat_view, 14.0, submerged);
        let old_color = liquid_transmitted_color(refracted, input.screen, size);
        if submerged {
            // The camera-side water is integrated by the underwater volume pass.
            transmitted_color = old_color;
            if refracted.confidence < 0.999 {
                transmitted_color = mix(liquid_opaque_color(input.screen, size), old_color, refracted.confidence);
            }
        } else {
            depth_in_water = select(clamp(length(refracted.position - surface), 0.0, 42.0), 42.0, refracted.depth <= 0.0);
            transmitted_color = water_above_volume(old_color, depth_in_water, sky_light, input.light.x);
        }
    }
    var color = mix(transmitted_color, reflected_color, fresnel);

    if frame.dimension == 0 && sky_light > 0.015 && !submerged {
        let sunlight = frame.sun_direction;
        let lit_surface = smoothstep(0.0, 0.06, sunlight.y) * solar_visibility(orbit);
        let sun_strength = lit_surface * cloud_sun_transmission(world, sunlight);
        let moon_altitude = smoothstep(-0.02, 0.40, orbit.moon.y);
        let moon_strength = moon_altitude * eclipse_moon_phase(orbit) * (1.0 - daylight()) * (1.0 - 0.85 * frame.rain);
        if sun_strength > 0.001 || moon_strength > 0.001 {
            let visibility = shadow_light(input.position, input.normal, input.light.y, false).strength;
            var direct = vec3<f32>(0.0);
            if sun_strength > 0.001 {
                let tint = eclipse_direct_sun_tint(sunlight.y);
                let solar = tint * mix(vec3<f32>(1.21), vec3<f32>(1.27, 1.12, 0.72), water_low_sun(sunlight.y));
                direct += water_glint(normal, eye, sunlight, footprint) * solar * sun_strength;
            }
            if moon_strength > 0.001 {
                direct += water_glint(normal, eye, orbit.moon, footprint) * vec3<f32>(0.21, 0.29, 0.45) * moon_strength;
            }
            color += direct * (visibility * visibility * sky_light);
        }

        if top > 0.65 && distance < 74.0 {
            let crest = smoothstep(0.023, 0.075, wake_height);
            let shallow = (1.0 - smoothstep(0.17, 0.65, depth_in_water)) * smoothstep(0.06, 0.18, length(slope));
            let breakup_uv = world.xz * 0.068 + vec2<f32>(0.026, -0.019) * frame.time;
            let breakup = textureSampleLevel(cloud_noise, cloud_noise_sampler, breakup_uv, 0.0).g;
            let foam = saturate((crest * 0.30 + shallow * 0.62) * smoothstep(0.24, 0.70, breakup))
                * (1.0 - smoothstep(42.0, 74.0, distance));
            let foam_color = vec3<f32>(0.57, 0.71, 0.75) * (0.09 + 0.72 * sun_strength + 0.16 * input.light.x);
            color = mix(color, foam_color, foam);
        }
    }
    return Surface(vec4<f32>(scene_fog(color, input.position, orbit), 1.0));
}

fn glass_surface(input: MaterialInput) -> Surface {
    let surface = (frame.view * vec4<f32>(input.position, 1.0)).xyz;
    let eye = unit(-input.position);
    let orbit = eclipse_orbit(eclipse_mode);
    var normal = input.normal;
    if block_pbr_maps() {
        let map = block_normal_map(input.uv).rg * 2.0 - 1.0;
        let bitangent = cross(input.normal, input.tangent.xyz) * input.tangent.w;
        normal = unit(input.tangent.xyz * map.x + bitangent * map.y + input.normal * sqrt(max(0.0, 1.0 - dot(map, map))));
    }
    let optical = liquid_interface(-eye, normal, 1.0 / 1.48);
    let reflected = reflect(-eye, normal);
    let size = vec2<i32>(textureDimensions(opaque_depth));
    let sky_light = smoothstep(0.35, 0.95, input.light.y);
    let reflected_color = liquid_reflection(input, surface, normal, reflected, vec2<f32>(0.0), optical.fresnel, orbit, sky_light, false, frame.eye_in == 1u, size);
    let ray = (frame.view * vec4<f32>(optical.transmission, 0.0)).xyz;
    let incident = (frame.view * vec4<f32>(-eye, 0.0)).xyz;
    let body = liquid_refraction(input, size, surface, ray, incident, 0.74, false);
    let back = liquid_transmitted_color(body, input.screen, size);
    let tint = input.albedo.rgb * input.tint.rgb;
    let coverage = input.albedo.a;
    let transmission = mix(vec3<f32>(1.0), pow(max(tint, vec3<f32>(0.001)), vec3<f32>(0.48)), saturate(coverage * 1.45));
    let lit_edges = tint * (0.08 + 0.23 * sky_light + 0.65 * input.light.x) * coverage * coverage * coverage;
    let filtered = back * transmission + lit_edges;
    let light = mix(filtered, reflected_color, optical.fresnel);
    // The opaque scene is already composed in light. Write the calculated transmission once.
    return Surface(vec4<f32>(scene_fog(light, input.position, orbit), 1.0));
}
