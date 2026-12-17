struct ShadowLight {
    strength: f32,
    transmission: vec3<f32>,
    // Mean thickness seen by the blocker search, including the open taps.
    thickness: f32,
    // Water column height and fractional coverage at the receiver.
    water: vec2<f32>,
}

fn shadow_texel(uv: vec2<f32>, side: f32) -> vec2<i32> {
    return clamp(vec2<i32>(uv * side), vec2<i32>(0), vec2<i32>(i32(side) - 1));
}

// Horizon renders depth from the unrotated sun. Directly sampling the column
// over a vertical face at noon projects the pattern of every leaf above it
// into vertical stripes. Follow the tilted light through that depth field,
// then run the expensive penumbra filter just once at the selected column.
fn shadow_receiver(position: vec3<f32>, bias: f32, source: vec3<f32>) -> vec4<f32> {
    let start = (frame.shadow_view_proj * vec4<f32>(position, 1.0)).xyz;
    let first = vec3<f32>(shadow_distort(start.xy) * vec2<f32>(0.5, -0.5) + 0.5, start.z - bias);
    if !iris_sun_path || source.y <= 0.05 || dot(frame.light_direction, source) < 0.70 {
        return vec4<f32>(first, 0.0);
    }
    let reach = smoothstep(0.05, 0.17, source.y)
        * (1.0 - smoothstep(0.34, 0.47, max(abs(first.x - 0.5), abs(first.y - 0.5))));
    if reach < 0.005 {
        return vec4<f32>(first, 0.0);
    }
    let axis = (frame.shadow_view_proj * vec4<f32>(mix(frame.light_direction, source, reach), 0.0)).xyz;
    let origin = vec3<f32>(start.xy, first.z);
    let inv_slope = 1.0 / max(-axis.z, 0.00001);
    // Sample one vertical block per step. A shallow sun may cast a tree's
    // shadow across a river, so cap the oblique ray at roughly 30 blocks.
    let stride = 1.0 / max(0.24, source.y);
    let taps = select(5u, 7u, shadow_detail > 0u);
    var sample = vec4<f32>(first, 0.0);
    var fallback = vec4<f32>(first, -1.0);
    let side_depth = 1.92 * smoothstep(0.28, 0.75, source.y);
    var last_height = -1.0;
    for (var i = 0u; i < taps; i++) {
        let depth = textureLoad(shadow_map, shadow_texel(sample.xy, frame.shadow_resolution), 0);
        let gap = sample.z - depth;
        // Compare at the actual height of the possible blocker. The old
        // column alone also sees leaves above the tilted light ray. Their
        // cut-outs would project all the way down a vertical trunk.
        if gap > 0.0 {
            let height = (origin.z - depth) * inv_slope;
            // A ray close to the crown's upper surface can intersect
            // the side of a block. Stop before projecting it past the rim.
            if sample.w > 0.0 && (height - sample.w) * source.y < side_depth {
                return sample;
            }
            if abs(height - last_height) > 0.12 {
                let t = max(0.0, height - 0.12);
                let clip = origin + axis * t;
                let uv = shadow_distort(clip.xy) * vec2<f32>(0.5, -0.5) + 0.5;
                if max(abs(uv.x - 0.5), abs(uv.y - 0.5)) < 0.49 {
                    let candidate = vec4<f32>(uv, clip.z, t);
                    let lit = textureSampleCompareLevel(shadow_map, shadow_sampler, uv, clip.z);
                    if lit <= 0.70 {
                        return candidate;
                    }
                    // A height field sees the top of a crown, whereas the
                    // tilted ray can pass through its side. Check successive
                    // slices below the top until one closes the opening.
                    if shadow_detail > 0u && t < 12.0 * stride {
                        let slices = select(2u, 3u, shadow_detail >= 2u);
                        let slice = 1.92 * stride / f32(slices);
                        for (var j = 1u; j <= slices; j++) {
                            let lower_t = t - slice * f32(j);
                            if lower_t <= 0.22 {
                                break;
                            }
                            let lower = origin + axis * lower_t;
                            let lower_uv = shadow_distort(lower.xy) * vec2<f32>(0.5, -0.5) + 0.5;
                            if textureSampleCompareLevel(shadow_map, shadow_sampler, lower_uv, lower.z) <= 0.70 {
                                return vec4<f32>(lower_uv, lower.z, lower_t);
                            }
                        }
                    }
                    // A confirmed opening at a reprojected height makes
                    // a better filter centre than an arbitrary ray step.
                    fallback = candidate;
                }
                last_height = height;
            }
        } else if fallback.w < 0.0 {
            fallback = sample;
        }
        // At sunrise and sunset the same vertical interval is a longer
        // trip along the ray. Preserve coverage without increasing taps.
        let t = sample.w + (0.63 + 0.22 * f32(i)) * stride;
        let clip = origin + axis * t;
        let uv = shadow_distort(clip.xy) * vec2<f32>(0.5, -0.5) + 0.5;
        sample = vec4<f32>(uv, clip.z, t);
    }
    return select(sample, fallback, fallback.w >= 0.0);
}

// The native shadow map has a radial warp. Its texels grow in world space
// toward the edge, so a fixed texel radius would blur distant shadows twice.
fn sun_shadow_filter(receiver: vec4<f32>, normal: vec3<f32>, depth_scale: f32,
                     source: vec3<f32>) -> vec3<f32> {
    let p = receiver.xyz;
    let side = max(1.0, frame.shadow_resolution);
    let radius = 2.0 * p.xy - 1.0;
    let r = length(radius);
    let stretch = 1.0 / max(0.08, 1.0 - r * frame.shadow_distortion);
    let texel = frame.shadow_center_texel * stretch;
    let ground_step = texel * sqrt(stretch);

    // Receiver-plane bias. A tap on the same sloping face should see the
    // same receiver, not count its raised edge as a nearby occluder.
    let clip_normal = (frame.shadow_view_proj * vec4<f32>(normal, 0.0)).xy;
    let planar = clip_normal * vec2<f32>(1.0, -1.0) * frame.shadow_distance;
    let gradient = planar + radius * (dot(radius, planar) * frame.shadow_distortion * stretch / max(0.0001, r));
    let facing = dot(normal, frame.light_direction);
    let slope = gradient * (texel * depth_scale * facing / max(0.018, facing * facing));
    let center = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z);

    // Four blocker probes as in Eclipse's variable-penumbra pass. The second
    // pair extends outside the narrow contact filter, even in full shadow.
    let probe_axis = array<vec2<f32>, 4>(
        vec2<f32>(0.89, 0.46), vec2<f32>(-0.46, 0.89),
        vec2<f32>(-0.89, -0.46), vec2<f32>(0.46, -0.89));
    var path = 0.0;
    var blockers = 0.0;
    let search = clamp(0.17 / ground_step, 1.12, 3.8);
    for (var i = 0u; i < 4u; i += 1u) {
        let step = probe_axis[i] * search;
        let sample_depth = textureLoad(shadow_map, shadow_texel(p.xy + step / side, side), 0);
        let gap = max(0.0, p.z + dot(step, slope) - sample_depth) / depth_scale;
        let weight = smoothstep(0.012, 0.055 + 0.18 * ground_step, gap);
        path += gap * weight;
        blockers += weight;
    }

    let thickness = 0.25 * path;
    if (center >= 0.999 && blockers <= 0.001) || (center <= 0.001 && blockers >= 3.999) {
        return vec3<f32>(center, center, thickness);
    }

    // The projected lookup can already be near the crown. Include the
    // receiver-to-slice distance when computing Eclipse's PCSS radius.
    let gap = path / max(blockers, 1.0) + max(0.0, receiver.w);
    let width = clamp(0.68 + 0.006 * gap / ground_step, 0.68, search);
    // Fixed disk offsets give a still image without a TAA resolve. The first
    // four taps are enough for the narrowest contact patch.
    let disk = array<vec2<f32>, 8>(
        vec2<f32>(0.462, 0.241), vec2<f32>(-0.241, 0.462),
        vec2<f32>(-0.462, -0.241), vec2<f32>(0.241, -0.462),
        vec2<f32>(0.936, -0.298), vec2<f32>(0.298, 0.936),
        vec2<f32>(-0.936, 0.298), vec2<f32>(-0.298, -0.936));
    let outer = smoothstep(0.88, 1.54, width);
    var visibility = center;
    let taps = select(4u, 8u, outer > 0.001);
    for (var i = 0u; i < taps; i += 1u) {
        let step = disk[i] * width;
        let sample = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + step / side, p.z + dot(step, slope));
        visibility += sample * select(1.0, outer, i >= 4u);
    }
    visibility /= 5.0 + 4.0 * outer;
    // A top-down shadow map aligns the holes of stacked cutouts. Outside
    // a single block the tilted light crosses different texels at each
    // level. Combine their transmittances instead of reusing one hole.
    let crossed = receiver.w * length(cross(frame.light_direction, source));
    let layers = smoothstep(0.35, 1.45, crossed) * saturate(0.5 * blockers + (1.0 - center));
    let through = visibility * mix(1.0, visibility * visibility, layers);
    return vec3<f32>(through, center, thickness);
}

fn eclipse_shadow_light(position: vec3<f32>, normal: vec3<f32>, sky_light: f32,
                        through_translucent: bool, direction: vec3<f32>) -> ShadowLight {
    let fallback = smoothstep(0.55, 0.94, sky_light);
    let outside = ShadowLight(fallback, vec3<f32>(1.0), 1.5 * (1.0 - fallback), vec2<f32>(0.0));
    if frame.has_shadow == 0u {
        return outside;
    }
    let facing = dot(normal, frame.light_direction);
    let toward_light = select(-normal, normal, facing >= 0.0);
    let offset = max(0.010, mix(1.62, 0.39, abs(facing)) * frame.shadow_center_texel);
    let origin = position + toward_light * offset;
    let depth_axis = vec3<f32>(frame.shadow_view_proj[0].z, frame.shadow_view_proj[1].z, frame.shadow_view_proj[2].z);
    let scale = max(abs(dot(depth_axis, frame.light_direction)), 1e-5);
    let bias = mix(0.054, 0.013, abs(facing)) * scale;
    let receiver = shadow_receiver(origin, bias, direction);
    let p = receiver.xyz;
    let edge = max(abs(p.x - 0.5), abs(p.y - 0.5));
    if edge >= 0.49 || p.z <= 0.0 || p.z >= 1.0 {
        return outside;
    }
    let filtered = sun_shadow_filter(receiver, normal, scale, direction);
    let fade = smoothstep(0.42, 0.49, edge);
    let visibility = mix(filtered.x, fallback, fade);
    var transmission = vec3<f32>(1.0);
    var water = vec2<f32>(0.0);
    if through_translucent && filtered.y > 0.09 {
        // Measure absorption from the actual receiver, even when light was
        // tested from an elevated point under an overhanging canopy.
        let base = shadow_position(origin);
        let depth = base.z - bias;
        let clear = textureSampleCompareLevel(shadow_map_translucent, shadow_sampler, base.xy, depth);
        var opaque = filtered.y;
        if receiver.w > 0.0 && clear < 0.995 {
            opaque = textureSampleCompareLevel(shadow_map, shadow_sampler, base.xy, depth);
        }
        let occlusion = saturate((opaque - clear) / max(0.001, opaque)) * (1.0 - fade);
        if occlusion > 0.005 {
            let cell = shadow_texel(base.xy, frame.shadow_resolution);
            let filter_color = textureLoad(shadow_color, cell, 0);
            if filter_color.a >= 0.995 {
                let water_depth = textureLoad(shadow_map_translucent, cell, 0);
                let water_path = max(0.0, base.z - water_depth) / scale;
                water = vec2<f32>(water_path * abs(frame.light_direction.y), occlusion);
            } else if color_shadows {
                // Horizon supplies linear glass colour. Eclipse squares its
                // gamma texel before normalising, then applies its alpha curve.
                let inverse_alpha = 1.0 - filter_color.a;
                let x = 1.0 - inverse_alpha * inverse_alpha;
                let tint = unit(filter_color.rgb + 0.0001) * (1.0 - x * x * x * x * x);
                transmission = mix(vec3<f32>(1.0), tint, occlusion);
            }
        }
    }
    let path = filtered.z + receiver.w * (1.0 - filtered.x);
    return ShadowLight(visibility, transmission, mix(path, outside.thickness, fade), water);
}

fn eclipse_colored_lamp(position: vec3<f32>, block_level: f32) -> vec3<f32> {
    if block_level <= 0.0 {
        return vec3<f32>(0.0);
    }
    // The non-LPV lightmap curve from Eclipse's diffuse_lighting.glsl.
    let curve = 1.0 - sqrt(1.0 - block_level);
    let core = saturate((block_level - 0.7) * (10.0 / 3.0));
    let power = mix(curve * curve, 2.5, core * core * core);
    let colored = block_light_color(position);
    if frame.dimension == -1 {
        // In the LPV, weak sources such as soul fire provide broad, coloured
        // bounce. Preserve the engine's occlusion and keep the colour of the
        // nearest emitter even when only one grid cell reaches the receiver.
        let weight = 1.0 - colored.a;
        let tint = mix(vec3<f32>(1.0, 0.5, 0.25), colored.rgb, 1.0 - weight * weight * weight);
        let cool = smoothstep(0.10, 0.73, colored.b - colored.r) * smoothstep(0.01, 0.35, colored.a);
        let spread = (1.0 - smoothstep(0.54, 0.84, block_level)) * cool;
        return tint * (power * (1.0 + 1.6 * spread));
    }
    return mix(vec3<f32>(1.0, 0.5, 0.25), colored.rgb, colored.a) * power;
}

fn eclipse_diffuse(cosine: f32) -> f32 {
    // Match the terminator used by the deferred pass, including its dead band.
    return saturate((cosine * 255.0 - 15.0) / 240.0);
}

fn eclipse_albedo(encoded: vec3<f32>) -> vec3<f32> {
    // Eclipse's cubic sRGB decode. Horizon has already removed gamma 2.2.
    let c = pow(max(encoded, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.2));
    return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}

fn eclipse_ground_source(position: vec3<f32>, skylight: f32, orbit: EclipseOrbit, direction: vec3<f32>) -> vec3<f32> {
    let sun = eclipse_sun_direction();
    if frame.dimension != 0 || skylight < 0.07 || direction.y <= 0.0 {
        return vec3<f32>(0.0);
    }
    // begin.csh sums the two spectra. composite1.vsh chooses one light
    // direction for both diffuse and specular shading, including the
    // terrain shadow, cloud attenuation and submerged light path.
    let above = saturate(sun.y / 0.04);
    let sunlight = textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb * (above * above);
    let moonlight = CLOUD_MOON_TINT * (0.009375 * eclipse_moon_phase(orbit)
        * smoothstep(-0.08, 0.03, orbit.moon.y));
    let beam = (sunlight + moonlight) * solar_visibility(orbit);
    if dot(beam, LUMA) < 0.00001 {
        return vec3<f32>(0.0);
    }
    return beam * cloud_sun_transmission(position + frame.camera_position, direction);
}

fn eclipse_end_visibility(position: vec3<f32>, normal: vec3<f32>, direction: vec3<f32>) -> f32 {
    // Convert the directional map to an island height field when its light
    // looks down. The perspective ray then crosses consecutive block columns
    // towards the vortex. Stepping exactly at cell boundaries keeps the long
    // diagonal shadows of the towers continuous, even for a grazing corner.
    if frame.has_shadow == 0u || frame.light_direction.y < 0.79 || normal.y < 0.55 {
        return 1.0;
    }
    let origin = position + normal * max(0.045, frame.shadow_center_texel);
    let start = (frame.shadow_view_proj * vec4<f32>(origin, 1.0)).xyz;
    let axis = (frame.shadow_view_proj * vec4<f32>(direction, 0.0)).xyz;
    let steps = select(15u, 26u, shadow_detail > 0u);
    let limit = min(58.0, max(0.0, END_LIGHT.y - frame.camera_position.y - position.y));
    let sweep = direction.xz - frame.light_direction.xz * direction.y / frame.light_direction.y;
    let fraction = fract(origin.xz + frame.camera_position.xz);
    let velocity = select(vec2<f32>(-1.0), vec2<f32>(1.0), sweep >= vec2<f32>(0.0));
    let delta = 1.0 / max(abs(sweep), vec2<f32>(1e-6));
    var next = select(fraction, 1.0 - fraction, sweep >= vec2<f32>(0.0)) * delta;
    var cell = 0.5 - fraction;
    var enter = 0.0;
    var shadow = 0.0;
    for (var i = 0u; i < steps; i++) {
        let leave = min(limit, min(next.x, next.y));
        var xy = start.xy + axis.xy * (0.5 * (enter + leave));
        if frame.light_direction.y > 0.9999 {
            xy = start.xy + frame.shadow_view_proj[0].xy * cell.x + frame.shadow_view_proj[2].xy * cell.y;
        }
        let uv = shadow_distort(xy) * vec2<f32>(0.5, -0.5) + 0.5;
        let edge = max(abs(uv.x - 0.5), abs(uv.y - 0.5));
        let z = start.z + axis.z * enter;
        if edge >= 0.495 || z <= 0.0 {
            break;
        }
        let lit = textureSampleCompareLevel(shadow_map, shadow_sampler, uv, z);
        let coverage = saturate((leave - enter) * 8.0);
        shadow = max(shadow, (1.0 - lit) * coverage * (1.0 - smoothstep(0.42, 0.495, edge)));
        if shadow >= 0.998 || leave >= limit {
            break;
        }
        enter = leave;
        if next.x < next.y {
            next.x += delta.x;
            cell.x += velocity.x;
        } else {
            next.y += delta.y;
            cell.y += velocity.y;
        }
    }
    return 1.0 - shadow * smoothstep(0.79, 0.96, frame.light_direction.y);
}

fn eclipse_end_key(position: vec3<f32>, normal: vec3<f32>) -> vec3<f32> {
    let to_light = END_LIGHT - (position + frame.camera_position);
    let direction = unit(to_light);
    // Perspective shadow projection about (0,190,0), FOV 77 degrees.
    let radial = length(to_light.xz) * 0.62859 / max(to_light.y, 0.001);
    let spot = (1.0 - smoothstep(0.25, 0.5, radial)) * smoothstep(0.0, 2.0, to_light.y);
    let diffuse = eclipse_diffuse(dot(normal, direction)) * spot;
    if diffuse <= 0.0 {
        return vec3<f32>(0.0);
    }
    return vec3<f32>(0.5, 0.4, 1.0) * diffuse * eclipse_end_visibility(position, normal, direction);
}

fn eclipse_world_shadow(position: vec3<f32>, geometric: vec3<f32>, skylight: f32, direction: vec3<f32>,
                        light: vec3<f32>, immersion: f32) -> ShadowLight {
    // A fully eclipsed or cloud-covered source needs no blocker search.
    if dot(light, LUMA) < 0.00001 {
        return ShadowLight(1.0, vec3<f32>(1.0), 0.0, vec2<f32>(0.0));
    }
    var shadow = eclipse_shadow_light(position, geometric, skylight, true, direction);
    // The native shadow map and the tilted celestial path have different
    // elevations. Convert via the water column height. At a shoreline the
    // ray can miss the water plane. Use the same entry as the water volume.
    let fallback = saturate(immersion * 4.0) * (1.0 - shadow.water.y);
    let coverage = shadow.water.y + fallback;
    if coverage > 0.005 {
        let vertical = (shadow.water.x * shadow.water.y + immersion * fallback) / coverage;
        let optical = vertical / max(0.035, direction.y);
        var focus = 1.0;
        if water_caustics && vertical > 0.001 && optical < 90.0 {
            let caustic = water_caustic_focus(position + frame.camera_position, direction, vertical);
            focus = mix(1.0, caustic, select(saturate(vertical), 1.0, frame.eye_in == 1u));
        }
        let through = exp(-WATER_ABSORPTION * optical) * focus;
        shadow.transmission *= mix(vec3<f32>(1.0), through, coverage);
    }
    return shadow;
}

fn eclipse_skylight_curve(sky_light: f32) -> f32 {
    let square = sky_light * sky_light;
    let fourth = square * square;
    let eighth = fourth * fourth;
    return (square + 2.0 * eighth * fourth * square * sky_light) / 3.0;
}

// Radiance and the components the post pass can occlude independently.
// Keep them in lighting space until the material has added its emission.
struct SceneLight {
    color: vec3<f32>,
    direct: f32,
    sky: f32,
    // Total and sky-only subsurface radiance, before multiplication by albedo.
    scatter: vec2<f32>,
}

fn eclipse_end_lighting(position: vec3<f32>, normal: vec3<f32>, sky_light: f32, lamp: vec3<f32>) -> SceneLight {
    let world = position + frame.camera_position;
    let facing = 0.7 * (1.0 + dot(normal, unit(position)));
    let floor_light = vec3<f32>(0.0032 + 0.02 * frame.night_vision) * (0.3 + facing);
    let ambient = vec3<f32>(0.30, 0.35, 1.0) * (0.05 * sky_light * sky_light);
    let key = eclipse_end_key(position, normal);
    // Match the light in the volumetric pass, including the flashes over
    // the outer islands. The same seed anchors each flash to its 200 m cell.
    let vortex = saturate(300.0 - length(world));
    var source = vec3<f32>(0.0, 200.0, 0.0);
    var tint = vec3<f32>(0.50, 0.40, 1.0);
    if vortex < 1.0 {
        let state = textureLoad(lightning_state, vec2<i32>(0), 0);
        let seed = state.b * 717.0;
        let cell = (floor(frame.camera_position / 200.0) + 0.5) * 200.0;
        let offset = vec3<f32>(hash21(vec2<f32>(seed, 1.0)), hash21(vec2<f32>(seed, 23.0)),
            hash21(vec2<f32>(seed, 131.0))) * 5.0 - 2.5;
        source = mix(cell + offset, source, vortex);
        tint = mix(vec3<f32>(0.75, 0.5, 1.0) * state.r, tint, vortex);
    }
    // With END_ISLAND_LIGHT enabled composite1 replaces the direct vortex
    // term with the projected key. Only the multiply scattered term remains.
    let phase = 100.0 * exp(-length(source - world) / 25.0);
    let square = sky_light * sky_light;
    let tint_power = tint * (square * square * square * square * phase * phase * 0.001);
    let glow = tint_power * (1.0 - exp(vec3<f32>(-0.006, -0.02, -0.02) * phase));
    let light = floor_light + ambient * (0.3 + facing) + glow + key + lamp;
    return SceneLight(light, dot(key, LUMA), dot(ambient, LUMA) * facing, vec2<f32>(0.0));
}

fn eclipse_nether_lighting(normal: vec3<f32>, lamp: vec3<f32>) -> SceneLight {
    let up = textureLoad(lightning_state, vec2<i32>(1, 0), 0).rgb;
    if normal.y > 0.999 {
        return SceneLight(up + lamp, 0.0, 0.0, vec2<f32>(0.0));
    }
    var irradiance = textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb;
    if normal.y > 0.0 {
        irradiance = mix(irradiance, up, normal.y);
    } else if normal.y < 0.0 {
        let down = textureLoad(lightning_state, vec2<i32>(3, 0), 0).rgb;
        irradiance = mix(irradiance, down, -normal.y);
    }
    let directional = max(0.0, dot(irradiance - up, LUMA));
    return SceneLight(irradiance + lamp, 0.0, directional, vec2<f32>(0.0));
}

fn eclipse_sss_sun(thickness: f32, density: f32, alignment: f32, visibility: f32, absorb: vec3<f32>) -> vec3<f32> {
    // Convert native world-space blocker distance to the path length used
    // by Eclipse's 1000x shadow depth channel. A dense stack absorbs more.
    let path = saturate(0.67 * thickness / max(0.001, 1.5 * density));
    let transmitted = (1.0 - path) * exp(-7.0 * path);
    let contact = 0.70 * exp(-1.75 * (1.0 - visibility));
    let depth = transmitted * mix(contact, 1.0, transmitted * 0.5);
    let angle = 1.0 - saturate(alignment);
    let phase = exp2(-25.0 * sqrt(angle)) + 0.5 * exp(-10.0 * angle);
    return depth * mix(absorb, vec3<f32>(1.0), depth) * (1.0 + phase * 20.0);
}

fn eclipse_surface_probe() -> vec4<f32> {
    if frame.dimension == 0 {
        return textureLoad(lightning_state, vec2<i32>(5, 0), 0);
    }
    return vec4<f32>(0.0);
}

fn scene_light(position: vec3<f32>, normal: vec3<f32>, light_levels: vec2<f32>, plant: bool,
               lightmap: vec3<f32>, dynamic_light: vec3<f32>, subsurface: f32, albedo: vec3<f32>,
               direction: vec3<f32>, shadow: ShadowLight, ground_source: vec3<f32>, sky_source: vec3<f32>) -> SceneLight {
    let levels = clamp((light_levels - 0.05) * 1.06, vec2<f32>(0.0), vec2<f32>(1.0));
    let lamp = eclipse_colored_lamp(position, levels.x) + dynamic_light;
    if frame.dimension == 1 {
        return eclipse_end_lighting(position, normal, levels.y, lamp);
    }
    if frame.dimension == -1 {
        return eclipse_nether_lighting(normal, lamp);
    }
    if frame.dimension != 0 {
        return SceneLight(lightmap + lamp * 0.18, 0.0, 0.0, vec2<f32>(0.0));
    }

    let sky_light = levels.y;
    let ray = unit(position);
    let sky_color = sky_source * eclipse_skylight_curve(sky_light);
    let dome_normal = normal.y / max(0.001, dot(abs(normal), vec3<f32>(1.0)));
    let facing_sky = select(saturate(dome_normal * 0.70 + 0.30), 1.0, plant);
    let sky_dome = mix(1.0 - 0.92 * sky_light, 1.0, facing_sky);
    let ambient = sky_color * sky_dome;
    let sky_response = dot(sky_color, LUMA) * 0.92 * sky_light * max(0.0, facing_sky - 0.30);

    let source_visibility = eclipse_diffuse(dot(normal, direction)) * shadow.strength;
    var sun_sss = vec3<f32>(0.0);
    var sky_sss = vec3<f32>(0.0);
    if subsurface > 0.009 && sky_light > 0.0 {
        let pigment = max(vec3<f32>(0.0), vec3<f32>(dot(albedo, LUMA)) - albedo * vec3<f32>(1.0, 1.1, 1.2));
        let absorb = exp(-20.0 * pigment);
        let sky_depth = 1.0 - pow(1.0 - pow(0.5 * sky_light * sky_light, 3.5), 5.0);
        sky_sss = sky_source * mix(absorb, vec3<f32>(1.0), sky_depth) * (sky_depth * subsurface * sky_light);
        if ground_source.r > 0.001 {
            sun_sss = eclipse_sss_sun(shadow.thickness, subsurface, dot(ray, direction), shadow.strength, absorb);
        }
    }

    let sky_access = saturate(frame.eye_light_smooth.y + sky_light);
    let access = sky_access * sky_access * smoothstep(0.032, 0.27, sky_light);
    let source = ground_source * shadow.transmission * access;
    let direct = source * source_visibility;
    let scatter = sun_sss * source * (1.0 - source_visibility) + sky_sss;

    let minimum = (mix(0.002, 0.0032, sky_light) + 0.02 * frame.night_vision)
        * (1.0 + 0.7 * dot(normal, ray));
    var flash = vec3<f32>(0.0);
    if sky_light > 0.12 && textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5 {
        flash = vec3<f32>(1.0, 2.25, 3.3) * (0.68 + 0.32 * normal.y) * sky_light * sky_light;
    }
    let light = minimum + ambient + scatter + direct + lamp + flash;
    return SceneLight(light, dot(direct, LUMA), sky_response, vec2<f32>(dot(scatter, LUMA), dot(sky_sss, LUMA)));
}

fn scene_fog(color: vec3<f32>, position: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    if frame.blindness > 0.0 || frame.darkness > 0.0 || frame.eye_in >= 2u || frame.dimension > 1 {
        return mix(color, frame.fog_color, vanilla_fog(position));
    }
    if frame.eye_in == 1u {
        // The water volume is integrated in the post chain; keep only the engine's terrain edge here.
        let range = max(length(position.xz), abs(position.y));
        let border = saturate((range - frame.fog_render.x) / max(0.01, frame.fog_render.y - frame.fog_render.x));
        return mix(color, frame.fog_color, border);
    }
    let engine = vanilla_fog(position);
    let ray = unit(position);
    let distance = length(position);
    let world_y = frame.camera_position.y + position.y;
    if frame.dimension == 1 {
        // Merge distant chunks into the same backdrop used on uncovered pixels.
        // The local vortex and void layers are evaluated after opaque terrain.
        let distant = 1.0 - exp(-max(0.0, distance - 90.0) * 0.0032);
        return mix(color, end_air(ray), max(distant, engine));
    }
    if frame.dimension == -1 {
        // Biome haze, smoke and plumes are integrated in nether_volume.
        // The far edge meets the unlit backdrop before that integration.
        let range = max(length(position.xz), abs(position.y));
        let border = smoothstep(frame.fog_render.x, max(frame.fog_render.x + 0.01, frame.fog_render.y), range);
        return color * (1.0 - border);
    }
    // The volume pass integrates outdoor air, including rain. Avoid a
    // second atmospheric veil on nearby foliage and shaded walls.
    var result = color;
    if frame.eye_light_smooth.y < 0.65 {
        let cave = 1.0 - smoothstep(0.12, 0.65, frame.eye_light_smooth.y);
        let density = 0.00037 + 0.00045 * exp(-max(0.0, world_y + 10.0) * 0.034);
        let warmth = vec3<f32>(0.020, 0.012, 0.008) * frame.eye_light_smooth.x;
        let air = vec3<f32>(0.0045, 0.0055, 0.0075) + warmth;
        result = mix(result, air, 1.0 - exp(-distance * density * cave));
    }
    let range = max(length(position.xz), abs(position.y));
    let border = smoothstep(frame.fog_render.x, max(frame.fog_render.x + 0.01, frame.fog_render.y), range);
    if border > 0.0 {
        result = mix(result, overworld_air(ray, orbit), border);
    }
    return result;
}
