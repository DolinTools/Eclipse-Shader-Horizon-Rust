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
}

// The shared probes are linear scene light. Keep the sky/terrain unit
// conversion in one place for both the reflected air and the river bed.
fn water_ambient_probe() -> vec3<f32> {
    return textureLoad(lightning_state, vec2<i32>(1, 0), 0).rgb * 0.75;
}

fn water_solar_probe() -> vec3<f32> {
    return textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb;
}

fn water_ground_probe() -> vec3<f32> {
    return textureLoad(lightning_state, vec2<i32>(3, 0), 0).rgb;
}

fn water_lightning_flash() -> bool {
    return frame.dimension == 0 && textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5;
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
    let view_position_h = frame.projection_inverse * vec4<f32>(ndc - frame.jitter, depth, 1.0);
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
        return LiquidInterface(vec3<f32>(0.0), 1.0);
    }
    let c_out = sqrt(discriminant);
    let rs = (eta * c_in - c_out) / max(eta * c_in + c_out, 0.0001);
    let rp = (c_in - eta * c_out) / max(c_in + eta * c_out, 0.0001);
    let bent = eta * direction + (eta * c_in - c_out) * normal;
    return LiquidInterface(bent, 0.5 * (rs * rs + rp * rp));
}

fn liquid_refraction(input: MaterialInput, size: vec2<i32>, surface: vec3<f32>, distortion: vec2<f32>, submerged: bool) -> LiquidDepth {
    var offset = distortion;
    if water_smudge > 0.001 {
        let smudge = hash21(vec2<f32>(liquid_pixel(input.screen, size)) + 5.3) - 0.5;
        offset += distortion * (smudge * 0.175 * water_smudge);
    }
    // Eclipse stretches the last part of the refracted image back into
    // the viewport. The fifth-power weight keeps its derivative continuous.
    let shifted = input.screen + offset;
    let sides = max(input.screen * shifted, (1.0 - input.screen) * (1.0 - shifted));
    let edge = saturate(max(sides.x, sides.y));
    let square = edge * edge;
    let uv = clamp(input.screen + offset * (1.0 - edge * square * square), vec2<f32>(0.0), vec2<f32>(1.0));

    // Iris checks the translucent mask at the distorted UV. Horizon's opaque
    // snapshot has no such mask. Reject a foreground or dry-side hit instead.
    var warped = liquid_read_depth(uv, size);
    if all(warped.pixel == liquid_pixel(input.screen, size)) {
        return warped;
    }
    if warped.depth > 0.0 {
        let view_normal = (frame.view * vec4<f32>(input.normal, 0.0)).xyz;
        let dry_side = dot(warped.position - surface, view_normal);
        if dry_side <= -0.18 {
            return warped;
        }
        warped.confidence = 1.0 - smoothstep(-0.18, 0.02, dry_side);
    } else if submerged || input.normal.y <= 0.85 {
        return warped;
    }
    // Fetch the straight ray only along the shoreline. Its depth must fade
    // with the colour or the attenuation will jump a pixel ahead of the bank.
    let straight = liquid_read_depth(input.screen, size);
    if warped.confidence <= 0.0 || (warped.depth <= 0.0 && straight.depth > 0.0) {
        return straight;
    }
    warped.position = mix(straight.position, warped.position, warped.confidence);
    return warped;
}

fn liquid_transmitted_color(center: LiquidDepth, source: vec2<f32>, size: vec2<i32>, max_dispersion: f32) -> vec3<f32> {
    var color = liquid_opaque_color(center.uv, size);
    let amount = vec2<f32>(max_dispersion);
    // Eclipse offsets red and blue in opposite directions. Keep the shift
    // fractional at every resolution instead of jumping by a whole pixel.
    let spread = clamp((center.uv - source) * 0.175, -amount, amount) * water_dispersion;
    let footprint = spread * vec2<f32>(size);
    if water_dispersion > 0.001 && dot(footprint, footprint) > 0.0625 {
        let red = center.uv + spread;
        let blue = center.uv - spread;
        let red_depth = textureLoad(opaque_depth, liquid_pixel(red, size), 0);
        let blue_depth = textureLoad(opaque_depth, liquid_pixel(blue, size), 0);
        let jump = max(abs(red_depth - center.depth), abs(blue_depth - center.depth));
        let same_surface = 1.0 - smoothstep(0.03, 0.17, jump / max(center.depth, 0.00004));
        if same_surface > 0.001 {
            let prism = vec3<f32>(liquid_opaque_color(red, size).r, color.g, liquid_opaque_color(blue, size).b);
            color = mix(color, prism, same_surface);
        }
    }
    if center.confidence < 0.999 {
        color = mix(liquid_opaque_color(source, size), color, center.confidence);
    }
    return color;
}

// Use the ray's depth to weight the four colour samples at a silhouette. A
// thin branch must not erase a whole pixel of otherwise valid reflection.
fn liquid_filtered_hit(hit: LiquidDepth, size: vec2<i32>) -> vec4<f32> {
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
    // At a leaf edge the closest texel alone still carries >= 1/4 of the
    // bilinear kernel. Renormalize that hit instead of filling it with sky.
    return vec4<f32>(color / max(total, 0.0001), smoothstep(0.04, 0.25, total));
}

fn water_history_hit(hit: LiquidDepth) -> vec4<f32> {
    // Iris's forward SSR samples colortex5 after reprojection. The history
    // here also contains the previous surface, so trust only an opaque hit
    // above our water plane whose projected depth agrees with that frame.
    let empty = vec4<f32>(0.0);
    if !water_history_available() || frame.in_water > 0.025 ||
            dot(frame.camera_motion, frame.camera_motion) > 2.25 || water_lightning_flash() {
        return empty;
    }
    let point = liquid_view_position(hit.uv, hit.depth);
    let world = (frame.view_inverse * vec4<f32>(point, 0.0)).xyz + frame.camera_motion;
    let clip = frame.previous_view_projection * vec4<f32>(world, 1.0);
    if clip.w <= 0.0 || clip.z <= 0.0 || clip.z > clip.w {
        return empty;
    }
    let uv = liquid_screen(clip);
    let edge = 0.5 - max(abs(uv.x - 0.5), abs(uv.y - 0.5));
    if edge <= 0.002 {
        return empty;
    }
    let old = textureSampleLevel(stable_scene_previous, reflection_sampler, uv, 0.0);
    let error = abs(old.a - log2(max(clip.z / clip.w, 1e-8)));
    if error >= 0.072 {
        return empty;
    }
    // Reject a flash, bright moving object or vanished silhouette. The
    // linear snapshot precedes atmospheric lighting, so allow for air glow.
    let live = textureLoad(opaque_color, hit.pixel, 0).rgb;
    let a = dot(old.rgb, LUMA);
    let b = dot(live, LUMA);
    let change = abs(a - b) / (0.047 + min(a, b));
    let confidence = (1.0 - smoothstep(0.018, 0.072, error)) * smoothstep(0.002, 0.028, edge)
        * (1.0 - smoothstep(2.0, 5.5, change));
    return vec4<f32>(old.rgb, confidence);
}

fn liquid_ssr(start_view: vec3<f32>, direction: vec3<f32>, size: vec2<i32>, submerged: bool, water_top: bool) -> LiquidReflection {
    let empty = LiquidReflection(vec3<f32>(0.0), 0.0, 0.0);
    let limit = select(min(320.0, frame.render_distance * 1.7320508), 40.0, submerged);
    let touch_near = (-0.055 - start_view.z) / max(direction.z, 0.0001);
    let distance = select(limit, min(limit, touch_near), direction.z > 0.0);
    if distance <= 0.09 {
        return empty;
    }
    let from_clip = frame.projection * vec4<f32>(start_view, 1.0);
    let to_clip = frame.projection * vec4<f32>(start_view + direction * distance, 1.0);
    if from_clip.w <= 0.0 || to_clip.w <= 0.0 {
        return empty;
    }
    let jitter_uv = frame.jitter * vec2<f32>(0.5, -0.5);
    let start_uv = liquid_screen(from_clip) + jitter_uv;
    let end_uv = liquid_screen(to_clip) + jitter_uv;
    let move_uv = end_uv - start_uv;
    let edge_uv = select(vec2<f32>(0.0005), vec2<f32>(0.9995), move_uv > vec2<f32>(0.0));
    let safe_axis = select(vec2<f32>(-0.00001), vec2<f32>(0.00001), move_uv > vec2<f32>(0.0));
    let edge_t = (edge_uv - start_uv) / select(safe_axis, move_uv, abs(move_uv) >= vec2<f32>(0.00001));
    let reach = clamp(min(edge_t.x, edge_t.y), 0.0, 1.0);
    let spread = length(move_uv * reach * vec2<f32>(size));
    if spread < 5.0 {
        return empty;
    }

    // Eclipse takes up to 30 steps. Its 0.0001 / linZ2 bias converts to a
    // reverse-Z interval proportional to (near + depth * far). Keep a bound
    // on that interval even on servers with a very large view distance.
    let z_start = from_clip.z / from_clip.w;
    let z_end = to_clip.z / to_clip.w;
    let step_size = clamp(ceil(spread / 3.5), 10.0, select(30.0, 18.0, submerged));
    let bias_range = clamp(frame.render_distance, 64.0, 256.0);
    let near = abs(frame.projection[3].z);
    // As in Eclipse, stagger first contact over the second half of a step.
    // Sweep back and forth so consecutive probes move at most 1/32 step.
    // Without temporal AA use the midpoint of that interval.
    let pixel = vec2<f32>(start_uv.x, 1.0 - start_uv.y) * vec2<f32>(size);
    let phase = f32(frame.frame_index % 32u) * (1.0 / 32.0);
    let noise = fract(52.9829189 * fract(dot(pixel, vec2<f32>(0.06711056, 0.00583715))) + phase);
    let offset = select(0.75, 0.5 + abs(noise - 0.5), water_history_available());
    // Pixel centers use the opposite vertical axis from the GLSL trace.
    let center = vec2<f32>(0.5, -0.5) / vec2<f32>(size);
    let dt = reach / step_size;
    var previous = mix(z_start, z_end, dt * offset);
    for (var i = 0u; i < 30u; i += 1u) {
        if f32(i) >= step_size {
            break;
        }
        let high = dt * (f32(i) + offset);
        let hit_uv = start_uv + move_uv * high + center;
        let hit_pixel = liquid_pixel(hit_uv, size);
        let hit_depth = textureLoad(opaque_depth, hit_pixel, 0);
        let ray_z = mix(z_start, z_end, high);
        let depth_bias = select(0.001, 0.0025, i == 0u) * (near + previous * bias_range);
        // Test a depth interval rather than bisecting across silhouettes.
        // A branch in front of the interval must not hide the entire sky.
        let upper_depth = max(previous + depth_bias, ray_z);
        let lower_depth = min(previous + depth_bias, ray_z);
        previous = ray_z;
        if hit_depth <= lower_depth || hit_depth >= upper_depth {
            continue;
        }
        let sample_uv = (vec2<f32>(hit_pixel) + 0.5) / vec2<f32>(size);
        let scene_hit = LiquidDepth(hit_uv, hit_pixel, hit_depth, liquid_view_position(sample_uv, hit_depth), 1.0);
        let ray_position = liquid_view_position(hit_uv, ray_z);
        let ray_distance = length(ray_position - start_view);
        let separation = length(scene_hit.position - ray_position);
        let thickness = min(2.0, 0.22 + ray_distance * 0.040);
        let water_thickness = min(3.2, max(thickness, length(ray_position) * depth_bias / max(upper_depth, 0.00001)));
        let tolerance = select(2.0 * thickness, 2.5 * water_thickness, water_top);
        let edge_weight = smoothstep(0.0, 0.009, min(0.5 - abs(hit_uv.x - 0.5), 0.5 - abs(hit_uv.y - 0.5)));
        var confidence = (1.0 - smoothstep(tolerance * 0.24, tolerance, separation)) * edge_weight
            * smoothstep(0.018, 0.19, ray_distance) * (1.0 - smoothstep(limit * 0.6875, limit, ray_distance));
        var history = vec4<f32>(0.0);
        if water_top {
            // Iris traces against a frame containing water. Horizon's opaque
            // copy exposes the bed, which cannot be hit from the air side.
            let height = (frame.view_inverse * vec4<f32>(scene_hit.position - start_view, 0.0)).y;
            confidence *= smoothstep(-0.08, 0.005, height);
            if height > 0.08 && confidence > 0.015 && ray_distance > 0.38 {
                history = water_history_hit(scene_hit);
            }
        }
        if confidence > 0.015 && scene_hit.depth > 0.0 {
            let weight = confidence * smoothstep(5.0, 15.0, spread);
            // A valid historical colour already has aerial perspective. A
            // zero remaining air path also skips the fallback haze integral.
            if history.a >= 0.995 {
                return LiquidReflection(history.rgb, weight, 0.0);
            }
            let sample = liquid_filtered_hit(scene_hit, size);
            return LiquidReflection(mix(sample.rgb, history.rgb, history.a),
                weight * mix(sample.a, 1.0, history.a), ray_distance * (1.0 - history.a));
        }
        // The first bracketed contact terminates the visible ray.
        return empty;
    }
    return empty;
}

fn liquid_environment(direction: vec3<f32>, orbit: EclipseOrbit, sky_light: f32, submerged: bool) -> vec3<f32> {
    if submerged {
        // In the Snell window's reflection, Eclipse attenuates the lower sky
        // hemisphere by a fifteen-block water column.
        let ground = water_ground_probe();
        return ground * exp(-WATER_ABSORPTION * 15.0) * (2.0 * sky_light);
    }
    if frame.dimension == 0 {
        return eclipse_atmosphere(direction, orbit) * sky_light;
    }
    if frame.dimension == 1 {
        return end_air(direction);
    }
    return frame.fog_color;
}

fn water_reflected_sky(ray: vec3<f32>, sky_light: f32) -> vec3<f32> {
    if sky_light <= 0.0001 {
        return vec3<f32>(0.0);
    }
    // prepare4 and skyCloudsFromTex use a world-space probe. The view and
    // the reflected ray now share the volume integrators, including outside
    // the frustum, with one bilinear lookup per unresolved reflection.
    var color = textureSampleLevel(cloud_view, reflection_sampler, cloud_probe_uv(ray), 0.0).rgb;
    if ray.y < 0.0 {
        let floor_light = 2.0 * water_ambient_probe();
        color = mix(floor_light, color, pow(saturate(1.0 + ray.y), 5.0));
    }
    return color * sky_light;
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

fn water_reflected_air(color: vec3<f32>, ray: vec3<f32>, distance: f32, sky_light: f32, orbit: EclipseOrbit) -> vec3<f32> {
    // The previous-frame reflection in Iris contains the air between the
    // surface and the hit. Horizon's opaque copy is taken before light shafts.
    // Integrate this secondary segment once, outside the SSR march.
    if frame.dimension != 0 || sky_light <= 0.001 || shafts_strength <= 0.0 {
        return color;
    }
    let sun = eclipse_sun_direction();
    let mu = clamp(dot(sun, ray), -1.0, 1.0);
    let ambient = water_ambient_probe();
    let source = water_solar_probe();
    let coefficient = (0.00225 + 0.006 * frame.rain) * shafts_strength;
    let haze = (1.0 - exp(-distance * coefficient)) * sky_light;
    let sky = ambient * (0.40 + 0.64 * frame.rain);
    let phase = fog_phase(mu) * solar_visibility(orbit) * smoothstep(-0.05, 0.13, sun.y);
    return mix(color, sky + source * (phase * 0.32), haze);
}

// RGB holds incident radiance. Alpha is the share that can still see a
// celestial body, so a reflected tree also occludes the solar highlight.
fn liquid_reflection(input: MaterialInput, view_position: vec3<f32>, normal: vec3<f32>,
                     reflected: vec3<f32>, gradient: vec2<f32>, fresnel: f32, orbit: EclipseOrbit,
                     sky_light: f32, planar: bool, submerged: bool, size: vec2<i32>) -> vec4<f32> {
    let planar_available = planar && frame.has_reflection == 1u && !submerged;
    var hit = LiquidReflection(vec3<f32>(0.0), 0.0, 0.0);
    let trace_range = select(112.0, 58.0, submerged);
    if water_mirror && fresnel > 0.024 && view_position.z > -trace_range {
        let direction_view = (frame.view * vec4<f32>(reflected, 0.0)).xyz;
        let normal_view = (frame.view * vec4<f32>(normal, 0.0)).xyz;
        let lift = select(0.035, 0.0, planar && !submerged);
        hit = liquid_ssr(view_position + normal_view * lift, direction_view, size, submerged, planar && !submerged);
        hit.weight *= smoothstep(0.024, 0.036, fresnel) * (1.0 - smoothstep(0.70 * trace_range, trace_range, -view_position.z));
        if planar && !submerged && hit.weight > 0.001 && hit.distance > 0.0 {
            hit.light = water_reflected_air(hit.light, reflected, hit.distance, sky_light, orbit);
        }
        if hit.weight > 0.985 && !submerged {
            return vec4<f32>(hit.light, 0.0);
        }
    }
    if submerged {
        let background = liquid_environment(reflected, orbit, sky_light, true);
        let transmission = exp(-WATER_ABSORPTION * hit.distance);
        let weight = hit.weight * (0.34 + 0.66 * smoothstep(0.015, 0.22, abs(reflected.y)));
        return vec4<f32>(background + (hit.light - background) * transmission * weight, 0.0);
    }

    let world = input.position + frame.camera_position;
    var mirror_weight = 0.0;
    var mirror_color = vec3<f32>(0.0);
    if water_mirror && planar_available {
        let mirror_direction = reflected * vec3<f32>(1.0, -1.0, 1.0);
        // Centre the proxy on the surface, not the eye. At large distances
        // the same wave slope then displaces the reflected image less.
        let mirror_distance = mix(26.0, 9.0, saturate(reflected.y));
        let mirror_pos = input.position + mirror_direction * mirror_distance;
        let clip = frame.projection * frame.view * vec4<f32>(mirror_pos, 1.0);
        let projected = liquid_screen(clip) + frame.jitter * vec2<f32>(0.5, -0.5);
        let uv = select(input.screen + gradient * vec2<f32>(0.037, -0.047), projected, clip.w > 0.0);
        let edge = min(min(uv.x, uv.y), 1.0 - max(uv.x, uv.y));
        let height_match = 1.0 - smoothstep(0.23, 1.20, abs(world.y - frame.water_plane));
        mirror_weight = height_match * smoothstep(0.0, 0.07, edge);
        if mirror_weight > 0.005 {
            let planar_color = textureSampleLevel(reflection, reflection_sampler, uv, 0.0).rgb;
            if frame.dimension == 0 {
                mirror_weight *= 1.0 - water_mirror_sky_mask(planar_color);
                // The stock mirror's sunrise fan does not match its plain sky
                // gradient. An unoccluded in-frame ray can still identify it.
                let sky_clip = frame.projection * frame.view * vec4<f32>(reflected, 0.0);
                let sky_uv = liquid_screen(sky_clip);
                let margin = min(min(sky_uv.x, sky_uv.y), 1.0 - max(sky_uv.x, sky_uv.y));
                // Off-screen, Iris falls back to the sky probe. Keep the
                // mirror as a partial occluder across the viewport boundary.
                let in_view = select(0.0, smoothstep(-0.14, 0.03, margin), sky_clip.w > 0.0);
                mirror_weight *= mix(0.08, 0.50, in_view);
                if sky_clip.w > 0.0 && margin > 0.0 && textureLoad(opaque_depth, liquid_pixel(sky_uv, size), 0) <= 0.0 {
                    mirror_weight *= 1.0 - smoothstep(0.0, 0.07, margin);
                }
            }
            // Horizon's mirror lights its geometry with vanilla daylight.
            // It only fills rays that missed the shader-lit opaque scene.
            let elevation = smoothstep(0.08, 0.68, eclipse_sun_direction().y);
            let terrain_fill = mix(vec3<f32>(0.30, 0.36, 0.42), vec3<f32>(0.64), elevation);
            mirror_color = planar_color * terrain_fill * mix(1.0, 0.22, orbit.dimming);
            if mirror_weight > 0.005 {
                mirror_color = water_reflected_air(mirror_color, reflected, mirror_distance, sky_light, orbit);
            }
        }
    }
    let sky_share = (1.0 - hit.weight) * (1.0 - mirror_weight);
    var light = mix(mirror_color * mirror_weight, hit.light, hit.weight);
    if sky_share > 0.001 {
        if frame.dimension == 0 {
            light += water_reflected_sky(reflected, sky_light) * sky_share;
        } else {
            light += liquid_environment(reflected, orbit, sky_light, false) * sky_share;
        }
    }
    return vec4<f32>(light, sky_share);
}

fn water_height(position: vec2<f32>, patchiness: f32) -> f32 {
    return dot(water_bands(position, patchiness), vec3<f32>(max(patchiness, 0.3) / 4.5));
}

fn water_wave_normal(position: vec2<f32>, eye_tangent: vec2<f32>, distance: f32, footprint: f32) -> vec3<f32> {
    let flat = vec3<f32>(0.0, 0.0, 1.0);
    if water_wave_strength <= 0.001 || footprint >= 2.5 {
        return flat;
    }
    // all_translucent.fsh first displaces the height field by the tangent
    // view ray. Fade only unresolved parallax near the grazing horizon.
    var patchiness = water_patchiness(position);
    var coord = position;
    let parallax = 1.0 - smoothstep(0.28, 1.25, footprint);
    if parallax > 0.001 {
        let height = water_height(position, patchiness);
        let displacement = 0.25 * exp(-7.0 * exp(-7.0 * height));
        coord -= eye_tangent * (parallax * displacement);
        patchiness = water_patchiness(coord);
    }
    // The same three anisotropic bands form h0, h(x + d), h(y + d).
    // A minimum footprint only matters once a wave is smaller than a pixel.
    let radius = mix(1.0, 0.15, patchiness) + min(distance / 384.0, 3.0);
    let delta = max(radius, footprint * 0.78);
    let h0 = water_height(coord, patchiness);
    let hx = water_height(coord + vec2<f32>(delta, 0.0), patchiness);
    let hy = water_height(coord + vec2<f32>(0.0, delta), patchiness);
    // Iris averages different subpixel phases with TAA. Approximate the
    // unresolved slope variance when Horizon renders without that history.
    let detail = inverseSqrt(1.0 + 3.5 * footprint * footprint);
    let slope = (vec2<f32>(hx, hy) - h0) * (detail * (1.0 - smoothstep(0.75, 2.5, footprint)) / delta);
    let crest = slope.x + slope.y;
    return unit(vec3<f32>(slope, max(0.10, 1.0 - crest * crest)));
}

fn water_ring_height(distance: f32) -> f32 {
    return sin(21.0 * distance) * smoothstep(-0.60, -0.30, distance)
        * (1.0 - smoothstep(-0.30, 0.0, distance));
}

fn water_rain_normal(position: vec2<f32>) -> vec3<f32> {
    // Radial normals from the nine neighbouring drops, as in Eclipse's
    // adaptation of Zavie's rain ripples. Skip samples outside the wave band.
    let uv = position * 4.25;
    let cell = floor(uv);
    var circles = vec2<f32>(0.0);
    for (var i = 0i; i < 9i; i += 1i) {
        let id = cell + vec2<f32>(f32(i % 3i - 1i), f32(i / 3i - 1i));
        var phase = fract(id.xyx * 0.1031);
        phase += dot(phase, phase.yzx + 19.19);
        let time = fract(0.9 * frame.time + (phase.x + phase.y) * phase.z);
        var seed = fract(id.xyx * vec3<f32>(0.1031, 0.1030, 0.0973));
        seed += dot(seed, seed.yzx + 19.19);
        let radial = id + fract((seed.xx + seed.yz) * seed.zy) - uv;
        let radius = length(radial);
        let d = radius - 1.7 * time;
        if d > -0.61 && d < 0.01 {
            let slope = (water_ring_height(d + 0.01) - water_ring_height(d - 0.01)) * 25.0;
            let decay = 1.0 - time;
            circles += radial * (slope * decay * decay / max(radius, 0.0001));
        }
    }
    circles /= 9.0;
    return vec3<f32>(circles, sqrt(max(0.0, 1.0 - dot(circles, circles))));
}

fn water_fresnel(view_cosine: f32) -> f32 {
    // shlickFresnelRoughness at smoothness 1 and dielectric F0 = 0.02.
    let shape = 1.0 - pow(saturate(view_cosine), 1.0 + 0.9 * exp(-4.0));
    let weight = (1.0 - 0.935 * exp(-3.0)) * pow(shape, 5.0 - 2.4 * exp(-4.0));
    return 0.02 + 0.98 * weight;
}

fn water_window(view_cosine: f32) -> f32 {
    // Eclipse softens the transition into total internal reflection. It
    // controls the transmitted alpha separately from the specular Fresnel.
    let edge = saturate((view_cosine - 0.46) * 10.0);
    let x = 1.0 - edge * edge;
    return 0.02 + 0.98 * x * x * x;
}

fn water_glint(normal: vec3<f32>, eye: vec3<f32>, light: vec3<f32>, footprint: f32) -> f32 {
    let towards = saturate(dot(normal, light));
    let half_vector = unit(light + eye);
    let h = saturate(dot(normal, half_vector));
    let lh = saturate(dot(light, half_vector));
    // Eclipse's single, narrow GGX lobe. Widen only the unresolved far
    // highlight to conserve its energy without a temporal filter.
    let roughness = 0.0001 + 0.00072 * smoothstep(0.07, 0.65, footprint);
    let denom = h * h * roughness + (1.0 - h * h);
    let distribution = roughness / (PI * denom * denom);
    let fresnel = 0.02 + 0.98 * exp2((-5.55473 * lh - 6.98316) * lh);
    let response = towards * distribution * fresnel / max(0.0001, mix(roughness * 0.25, 1.0, lh * lh));
    return min(response, 2400.0);
}

fn water_scatter_integral(path: f32, relative_depth: f32) -> vec3<f32> {
    let coefficient = WATER_ABSORPTION * (1.0 + relative_depth);
    return WATER_SCATTER * (1.0 - exp(-coefficient * path)) / coefficient;
}

fn water_above_volume(through: vec3<f32>, path: f32, eye: vec3<f32>, light: vec2<f32>,
                      source: vec3<f32>, direction: vec3<f32>) -> vec3<f32> {
    // Integrate both exponentials from waterVolumetrics_alt in closed form
    // over Eclipse's twelve-block scattering interval. The surface shadow is
    // reused along the ray instead of marching the entire river per pixel.
    let span = min(path, 12.0);
    let ambient_depth = water_ambient_depth(eye.y - 0.333);
    // In Eclipse, composite clears colortex14.z before composite3 decodes
    // the water lightmap. The above-water volume therefore uses the inside
    // minimum (0.5 * 0.004), not a second copy of the bed's sky irradiance.
    // The fully submerged integrator still receives the full sky probe.
    var ambient = vec3<f32>(0.002 + 0.02 * frame.night_vision);
    ambient += vec3<f32>(0.13, 0.064, 0.026) * light.x * light.x;
    if water_lightning_flash() {
        ambient += vec3<f32>(1.3, 1.5, 3.0) * light.y;
    }
    let diffuse = ambient * exp(-WATER_ABSORPTION * ambient_depth)
        * water_scatter_integral(span, abs(eye.y));
    var beam = vec3<f32>(0.0);
    if dot(source, LUMA) > 0.0 {
        beam = source * fog_phase(dot(-eye, direction))
            * water_scatter_integral(span, 1.0 / max(abs(direction.y), 0.035));
    }
    let distance = max(path, 1.0 - light.y);
    let extinction = exp(-WATER_ABSORPTION * distance);
    let transmittance = extinction + exp(-WATER_ABSORPTION * 25.0) * frame.night_vision;
    // composite1 applies wavelength-dependent absorption to the bed. In
    // composite4 the water volume then blends it with the mean transmission
    // stored in the alpha channel of the behind-translucents buffer.
    var volume = extinction;
    if path >= 12.0 {
        volume = exp(-WATER_ABSORPTION * 12.0);
    } else if path < distance {
        volume = exp(-WATER_ABSORPTION * span);
    }
    return through * transmittance * dot(volume, vec3<f32>(1.0 / 3.0)) + diffuse + beam;
}

fn water_surface(input: MaterialInput) -> Surface {
    let world = input.position + frame.camera_position;
    let top = abs(input.normal.y);
    let surface = (frame.view * vec4<f32>(input.position, 1.0)).xyz;
    let distance = length(input.position);
    let eye = -input.position / max(distance, 0.00001);
    let orbit = eclipse_orbit(eclipse_mode);
    let submerged = frame.eye_in == 1u;
    let pixel_angle = 2.0 * abs(frame.projection_inverse[1].y) / max(frame.resolution.y, 1.0);
    let facing = max(abs(dot(eye, input.normal)), 0.02);
    let footprint = pixel_angle * distance / facing;

    // Use the surface's actual UV basis on flowing water and waterfalls.
    // Reverse both tangents on the underside so both faces share one field.
    let sign_face = select(1.0, -1.0, submerged);
    let tangent = input.tangent.xyz * sign_face;
    let bitangent = cross(input.normal, tangent) * input.tangent.w;
    let view_tangent = vec2<f32>(dot(eye, tangent), dot(eye, bitangent)) / max(facing, 0.05);
    let flow = abs(input.normal.xz) * (frame.time * 2.0);
    let wall = mix(world.xy + flow, world.zy + flow.yx, abs(input.normal.x));
    let plane = mix(wall, world.xz, top);
    var bump = water_wave_normal(plane, view_tangent, distance, footprint);
    if frame.rain > 0.002 && frame.precipitation == 1u && distance < 35.0 && footprint < 0.058
            && top > 0.32 && input.light.y > 0.85 && water_wave_strength > 0.001 {
        let strength = 0.60 * frame.rain * smoothstep(0.85, 1.0, input.light.y)
            * (1.0 - smoothstep(10.0, 35.0, distance)) * (1.0 - smoothstep(0.013, 0.058, footprint));
        bump = unit(bump + water_rain_normal(world.xz) * strength);
    }
    bump = unit(mix(vec3<f32>(0.0, 0.0, 1.0), bump, water_wave_strength));

    let wave_offset = input.position.xz + (frame.camera_position.xz - wave_anchor(frame.camera_position.xz));
    let wave_uv = wave_offset / (vec2<f32>(WAVE_SIZE) * WAVE_CELL);
    var wake_height = 0.0;
    if water_simulation && top > 0.5 && dot(wave_uv, wave_uv) < 0.24 {
        let state = textureLoad(wave_state, vec2<i32>(0), 0).ba;
        if abs(state.y) > 1.0 && abs(world.y - state.x) <= 0.9 {
            let wake = textureSampleLevel(wave_state, reflection_sampler, wave_uv + 0.5, 0.0);
            let resolved = 1.0 - smoothstep(0.16, 0.58, footprint);
            let weight = saturate(sqrt(sqrt(abs(wake.r))) * water_wave_strength) * resolved;
            let wake_normal = unit(vec3<f32>(-wake.ba * 2.0, 1.0));
            bump = unit(mix(bump, wake_normal, weight));
            wake_height = max(0.0, wake.r) * resolved;
        }
    }

    let normal = unit(tangent * bump.x + bitangent * bump.y + input.normal * bump.z);
    let cosine = saturate(dot(eye, normal));
    let fresnel = water_fresnel(cosine);
    let opacity = select(fresnel, water_window(cosine), submerged);
    var reflected = reflect(-eye, normal);
    if top > 0.85 && !submerged {
        // A steep ripple can send a grazing ray into the next crest. The
        // unresolved continuation stays on the air side of the interface.
        let upper = 0.5 * (reflected.y + sqrt(reflected.y * reflected.y + 0.0016));
        reflected = unit(vec3<f32>(reflected.x, upper, reflected.z));
    }
    let size = vec2<i32>(textureDimensions(opaque_depth));
    let sky = saturate((input.light.y - 0.90) * 10.0);
    let skylight = 1.0 - (1.0 - sky * sky) * (1.0 - sky * sky);
    let reflection_light = liquid_reflection(input, surface, normal, reflected, bump.xy, fresnel,
        orbit, skylight, top > 0.52, submerged, size);

    let sun = eclipse_sun_direction();
    let direction = select(orbit.moon, sun, sun.y > 0.0);
    var source = vec3<f32>(0.0);
    var visibility = 0.0;
    if frame.dimension == 0 && input.light.y > 0.1 && !submerged {
        if sun.y > 0.0 {
            source = water_solar_probe()
                * (smoothstep(0.0, 0.075, sun.y) * solar_visibility(orbit));
        } else {
            source = vec3<f32>(0.763586, 0.816379, 1.0) * 0.009375 * eclipse_moon_phase(orbit)
                * (1.0 - daylight()) * smoothstep(0.0, 0.35, orbit.moon.y) * (1.0 - 0.85 * frame.rain);
        }
        if dot(source, LUMA) > 0.001 {
            let shadow = eclipse_shadow_light(input.position, input.normal, input.light.y, false, direction);
            visibility = shadow.strength * cloud_sun_transmission(world, direction);
        }
    }

    var color = reflection_light.rgb * fresnel;
    var depth_in_water = 8.0;
    if opacity < 0.9999 {
        // The Iris composite flips its Y offset for OpenGL. Horizon UVs
        // already increase downwards, so both channels use the same sign.
        let strength = 0.5 / (1.0 + pow(distance, 0.8) * select(1.0, 0.1, submerged));
        let refracted = liquid_refraction(input, size, surface, -bump.xy * strength, submerged);
        var through = liquid_transmitted_color(refracted, input.screen, size, 0.035 * strength);
        if !submerged {
            depth_in_water = length(refracted.position - surface);
            if top > 0.85 && refracted.depth > 0.0 {
                // Eclipse absorbs the bed before refracting it. Recover the
                // water entry on the displaced ray, avoiding the lateral offset.
                let bed = (frame.view_inverse * vec4<f32>(refracted.position, 0.0)).xyz;
                let submerged_fraction = saturate((input.position.y - bed.y) / max(-bed.y, 0.001));
                depth_in_water = length(bed) * submerged_fraction;
            }
            depth_in_water = select(min(depth_in_water, 112.0), 112.0, refracted.depth <= 0.0);
            through = water_above_volume(through, depth_in_water, eye, input.light,
                source * (visibility * input.light.y), direction);
        }
        color += through * ((1.0 - opacity) * (254.0 / 255.0));
    }

    if frame.dimension == 0 && !submerged {
        let visibility_glint = visibility * visibility * skylight * reflection_light.a;
        if visibility_glint > 0.001 {
            color += source * (water_glint(normal, eye, direction, footprint) * visibility_glint);
        }
        if top > 0.65 && distance < 74.0 && (depth_in_water < 0.65 || wake_height > 0.023) {
            let crest = smoothstep(0.023, 0.075, wake_height);
            let shallow = (1.0 - smoothstep(0.17, 0.65, depth_in_water)) * smoothstep(0.06, 0.18, length(bump.xy));
            let breakup_uv = world.xz * 0.068 + vec2<f32>(0.026, -0.019) * frame.time;
            let breakup = textureSampleLevel(cloud_noise, cloud_noise_sampler, breakup_uv, 0.0).g;
            let foam = saturate((crest * 0.30 + shallow * 0.32) * smoothstep(0.24, 0.70, breakup))
                * (1.0 - smoothstep(42.0, 74.0, distance));
            let foam_color = vec3<f32>(0.57, 0.71, 0.75) * (0.09 + 0.42 * source * visibility + 0.16 * input.light.x);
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
    let front_uv = liquid_screen(frame.projection * vec4<f32>(surface + incident * 0.74, 1.0));
    let back_uv = liquid_screen(frame.projection * vec4<f32>(surface + ray * 0.74, 1.0));
    let shift = clamp(back_uv - front_uv, vec2<f32>(-0.09), vec2<f32>(0.09));
    let body = liquid_refraction(input, size, surface, shift, false);
    let back = liquid_transmitted_color(body, input.screen, size, 0.008);
    let tint = input.albedo.rgb * input.tint.rgb;
    let coverage = input.albedo.a;
    let transmission = mix(vec3<f32>(1.0), pow(max(tint, vec3<f32>(0.001)), vec3<f32>(0.48)), saturate(coverage * 1.45));
    let lit_edges = tint * (0.08 + 0.23 * sky_light + 0.65 * input.light.x) * coverage * coverage * coverage;
    let filtered = back * transmission + lit_edges;
    let light = mix(filtered, reflected_color.rgb, optical.fresnel);
    // The opaque scene is already composed in light. Write the calculated transmission once.
    return Surface(vec4<f32>(scene_fog(light, input.position, orbit), 1.0));
}
