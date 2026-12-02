struct ShadowLight {
    strength: f32,
    transmission: vec3<f32>,
}

fn shadow_texel(uv: vec2<f32>, side: f32) -> vec2<i32> {
    return clamp(vec2<i32>(uv * side), vec2<i32>(0), vec2<i32>(i32(side) - 1));
}

fn shadow_blocker(uv: vec2<f32>, depth: f32, side: f32) -> vec2<f32> {
    let stored = textureLoad(shadow_map, shadow_texel(uv, side), 0);
    let blocked = select(0.0, 1.0, stored < depth);
    return vec2<f32>(stored * blocked, blocked);
}

fn sun_shadow_filter(p: vec3<f32>, depth: f32, normal: vec3<f32>, side: f32) -> vec2<f32> {
    let center = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, depth);
    let radius = 1.3 / side;
    let axis = vec2<f32>(0.89, 0.46);
    let perp = vec2<f32>(-0.46, 0.89);
    let a = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + axis * radius, depth);
    let b = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy - axis * radius, depth);
    let c = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + perp * radius, depth);
    let d = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy - perp * radius, depth);
    let contact = (center * 2.0 + a + b + c + d) / 6.0;

    // Keep the tight PCF result on contact edges. Other penumbras grow with the
    // receiver's true distance from the blockers in the orthographic shadow map.
    if contact < 0.015 || contact > 0.985 {
        return vec2<f32>(contact, center);
    }
    let blocker = shadow_blocker(p.xy, depth, side)
        + shadow_blocker(p.xy + axis * radius * 2.0, depth, side)
        + shadow_blocker(p.xy - perp * radius * 2.0, depth, side);
    if blocker.y < 0.5 {
        return vec2<f32>(contact, center);
    }
    let view_depth = vec3<f32>(frame.shadow_view_proj[0].z, frame.shadow_view_proj[1].z, frame.shadow_view_proj[2].z);
    let depth_per_block = max(abs(dot(view_depth, frame.light_direction)), 1e-5);
    let gap = max(0.0, depth - blocker.x / blocker.y) / depth_per_block;
    let grazing = mix(1.25, 0.9, abs(dot(normal, frame.light_direction)));
    let penumbra = clamp(gap * 0.0105 * grazing / max(0.018, frame.shadow_center_texel), 0.0, 5.7);
    if penumbra < 0.65 {
        return vec2<f32>(contact, center);
    }
    let outer = (1.15 + penumbra) / side;
    let u = vec2<f32>(0.31, 0.95) * outer;
    let v = vec2<f32>(-0.95, 0.31) * outer;
    let f = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + u, depth);
    let g = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy - u, depth);
    let h = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + v, depth);
    let j = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy - v, depth);
    return vec2<f32>(mix(contact, (f + g + h + j) * 0.25, smoothstep(0.5, 4.5, penumbra) * 0.74), center);
}

fn shadow_light(position: vec3<f32>, normal: vec3<f32>, sky_light: f32, through_translucent: bool) -> ShadowLight {
    // Beyond the shadow map, the sky light still distinguishes caves from open terrain.
    let fallback = smoothstep(0.55, 0.94, sky_light);
    if frame.has_shadow == 0u {
        return ShadowLight(fallback, vec3<f32>(1.0));
    }
    let flatness = abs(dot(normal, frame.light_direction));
    let offset = max(0.018, mix(0.84, 0.39, flatness) * frame.shadow_center_texel);
    let p = shadow_position(position + normal * offset);
    let edge = max(abs(p.x - 0.5), abs(p.y - 0.5));
    if edge >= 0.49 || p.z <= 0.0 || p.z >= 1.0 {
        return ShadowLight(fallback, vec3<f32>(1.0));
    }
    let side = max(frame.shadow_resolution, 1.0);
    let depth = p.z - mix(0.00028, 0.00012, flatness);
    let filtered = sun_shadow_filter(p, depth, normal, side);
    let fade = smoothstep(0.42, 0.49, edge);
    let visibility = mix(filtered.x, fallback, fade);
    var transmission = vec3<f32>(1.0);
    if through_translucent && (color_shadows || water_caustics) && filtered.y > 0.09 {
        let clear = textureSampleCompareLevel(shadow_map_translucent, shadow_sampler, p.xy, depth - 0.00005);
        let occlusion = saturate((filtered.y - clear) / filtered.y) * (1.0 - fade);
        if occlusion > 0.005 {
            let size = vec2<i32>(textureDimensions(shadow_color));
            let cell = clamp(vec2<i32>(p.xy * vec2<f32>(size)), vec2<i32>(0), size - 1);
            let filter_color = textureLoad(shadow_color, cell, 0);
            if filter_color.a >= 0.995 {
                let bright = select(0.0, 0.44 * caustic_pattern(position + frame.camera_position), water_caustics);
                // Optical distance is the difference between the water's surface and the receiver.
                let water_depth = textureLoad(shadow_map_translucent, shadow_texel(p.xy, side), 0);
                let view_depth = vec3<f32>(frame.shadow_view_proj[0].z, frame.shadow_view_proj[1].z, frame.shadow_view_proj[2].z);
                let water_path = max(0.0, p.z - water_depth) / max(1e-5, abs(dot(view_depth, frame.light_direction)));
                let absorb = exp(-vec3<f32>(0.33, 0.10, 0.044) * (water_path + 0.73));
                let focus = bright * exp(-water_path * 0.14);
                transmission = mix(vec3<f32>(1.0), absorb * (1.0 + focus), occlusion);
            } else if color_shadows {
                let tint = mix(vec3<f32>(1.0), max(filter_color.rgb, vec3<f32>(0.06)), saturate(filter_color.a * 1.37));
                transmission = mix(vec3<f32>(1.0), tint, occlusion);
            }
        }
    }
    return ShadowLight(visibility, transmission);
}

fn eclipse_colored_lamp(position: vec3<f32>, block_level: f32) -> vec3<f32> {
    if block_level <= 0.005 {
        return vec3<f32>(0.0);
    }
    // Bliss/Eclipse lightmap response: a soft falloff and a hotter core near the emitter.
    let curve = 1.0 - sqrt(1.0 - saturate(block_level));
    let core = saturate((block_level - 0.7) * (10.0 / 3.0));
    let power = mix(0.89 * curve * curve, 1.31, core * core * core * core);
    let colored = block_light_color(position);
    let bulb = mix(vec3<f32>(1.0, 0.45, 0.17), colored.rgb, colored.a * 0.93);
    return bulb * power;
}

fn eclipse_ground_sun(position: vec3<f32>, skylight: f32, orbit: EclipseOrbit) -> vec3<f32> {
    let elevation = frame.sun_direction.y;
    if frame.dimension != 0 || skylight < 0.16 || elevation <= 0.0 {
        return vec3<f32>(0.0);
    }
    let sun_above = saturate(elevation / 0.075);
    // The low Sun sends less diffuse energy onto the shore. The concentrated
    // sky and water reflections have their own radiance and phase response.
    let daylight_energy = mix(0.76, 1.64, smoothstep(0.18, 0.59, elevation));
    let beam_strength = sun_above * sun_above * solar_visibility(orbit) * daylight_energy * (1.0 - 0.17 * frame.thunder);
    if beam_strength < 0.001 {
        return vec3<f32>(0.0);
    }
    let cloud_shadow = cloud_sun_transmission(position + frame.camera_position, frame.sun_direction);
    return eclipse_solar_transmission(elevation) * (beam_strength * cloud_shadow);
}

fn eclipse_end_key(position: vec3<f32>, normal: vec3<f32>) -> vec3<f32> {
    let to_light = END_LIGHT - (position + frame.camera_position);
    let distance = length(to_light);
    let direction = to_light / max(distance, 0.001);
    // The original End light hangs at y=190 and has a 77-degree perspective cone.
    let spot = smoothstep(0.7826, 0.927, direction.y);
    let attenuation = 1.0 / (1.0 + dot(to_light, to_light) / 14400.0);
    return vec3<f32>(1.69, 0.84, 2.46) * saturate(dot(normal, direction)) * spot * attenuation;
}

fn eclipse_world_shadow(position: vec3<f32>, geometric: vec3<f32>, normal: vec3<f32>,
                        skylight: f32, subsurface: f32, orbit: EclipseOrbit) -> ShadowLight {
    let above_horizon = frame.sun_direction.y > 0.0;
    let sun_applies = above_horizon && (subsurface > 0.0 || dot(normal, frame.sun_direction) > 0.0);
    let moon_applies = !above_horizon && orbit.moon.y > 0.0 && dot(normal, orbit.moon) > 0.0
        && dot(frame.light_direction, orbit.moon) > 0.91;
    if frame.dimension == 0 && skylight > 0.17 && (sun_applies || moon_applies) {
        return shadow_light(position, geometric, skylight, sun_applies);
    }
    return ShadowLight(1.0, vec3<f32>(1.0));
}

fn eclipse_skylight_curve(sky_light: f32) -> f32 {
    let square = sky_light * sky_light;
    let fourth = square * square;
    let eighth = fourth * fourth;
    return (square + 2.0 * eighth * fourth * square * sky_light) / 3.0;
}

fn scene_light(position: vec3<f32>, normal: vec3<f32>, light_levels: vec2<f32>, plant: bool,
               lightmap: vec3<f32>, dynamic_light: vec3<f32>, subsurface: f32,
               orbit: EclipseOrbit, shadow: ShadowLight, ground_sun: vec3<f32>) -> vec3<f32> {
    let lamp = eclipse_colored_lamp(position, light_levels.x);
    if frame.dimension == 1 {
        let ambient = vec3<f32>(0.098, 0.065, 0.163) * (0.70 + 0.30 * saturate(normal.y * 0.5 + 0.5));
        return ambient + eclipse_end_key(position, normal) + lamp + dynamic_light;
    }
    if frame.dimension == -1 {
        let below = 0.62 - 0.38 * normal.y;
        let red_bounce = vec3<f32>(0.25, 0.065, 0.027) * below;
        let floor_light = 0.53 + 0.47 * saturate((position.y + frame.camera_position.y - 31.0) / 74.0);
        return lightmap * vec3<f32>(0.68, 0.43, 0.34) + red_bounce * floor_light + lamp * 0.63 + dynamic_light;
    }
    if frame.dimension != 0 {
        return lightmap + lamp * 0.18 + dynamic_light;
    }

    let sky_light = saturate(light_levels.y);
    let sun_dir = frame.sun_direction;
    let ndl = dot(normal, sun_dir);
    let twilight = exp(-abs(sun_dir.y) * 7.8);
    let sunlit = daylight();
    let weather = saturate(frame.rain * 0.82 + frame.thunder * 0.50);
    let daylight_ambient = sunlit * mix(1.0, 0.13, orbit.dimming);
    let hemi = saturate(normal.y * 0.5 + 0.5);
    // Eclipse projects the ambient hemisphere onto the material normal. In full
    // skylight a wall sees about 36% of the dome received by an upward face.
    let dome_normal = normal.y / max(0.001, dot(abs(normal), vec3<f32>(1.0)));
    let facing_sky = select(saturate(dome_normal * 0.70 + 0.30), 1.0, plant);
    let sky_dome = mix(1.0 - 0.92 * sky_light, 1.0, facing_sky);
    let morning = smoothstep(0.10, 0.67, sun_dir.y);
    let clear_sky = mix(vec3<f32>(0.122, 0.173, 0.255), vec3<f32>(0.225, 0.316, 0.443), morning);
    let storm_sky = vec3<f32>(0.145, 0.172, 0.206);
    let horizon_lobe = 0.13 + 0.87 * saturate(dot(normal, unit(vec3<f32>(sun_dir.x, 0.0, sun_dir.z))));
    let twilight_fill = vec3<f32>(0.119, 0.053, 0.030) * twilight * horizon_lobe * (1.0 - weather) * (1.0 - orbit.dimming);
    let min_night = vec3<f32>(0.017, 0.027, 0.055) * (0.56 + 0.44 * hemi);
    let sky_fill = (mix(clear_sky, storm_sky, weather) * daylight_ambient + twilight_fill) * sky_dome;
    let ambient = (min_night + sky_fill) * eclipse_skylight_curve(sky_light);

    let sun_visibility = shadow.strength;
    var scattered = vec3<f32>(0.0);
    if subsurface > 0.0 && ground_sun.r > 0.001 {
        let back = saturate(0.47 - 0.63 * ndl);
        let toward_camera = saturate(dot(unit(position), sun_dir) * 0.5 + 0.5);
        scattered = vec3<f32>(1.0, 0.82, 0.47) * subsurface * back * back * (0.18 + 0.82 * toward_camera)
            * mix(sun_visibility, saturate(sun_visibility + 0.30 * sky_light), 0.60);
    }
    let diffuse = shadow.transmission * sun_visibility * saturate(ndl);
    let beam = ground_sun * (diffuse + scattered);
    let moon_altitude = smoothstep(0.0, 0.36, orbit.moon.y);
    let phase_light = 0.5 - 0.5 * dot(frame.sun_direction, orbit.moon);
    let moon_fill = vec3<f32>(0.075, 0.129, 0.26) * moon_altitude * phase_light * (1.0 - sunlit) * (1.0 - weather * 0.75);
    // Horizon's map follows its own moon. Ease in that map only when the two lunar directions agree.
    let moon_agreement = smoothstep(0.91, 0.998, dot(frame.light_direction, orbit.moon));
    let moon_diffuse = mix(1.0, shadow.strength, moon_agreement) * saturate(dot(normal, orbit.moon));
    let cave = vec3<f32>(0.0069, 0.0078, 0.011) + vec3<f32>(0.016 * frame.brightness);
    let vision = vec3<f32>(frame.night_vision * 0.46);
    var flash = vec3<f32>(0.0);
    if light_levels.y > 0.12 && textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5 {
        flash = vec3<f32>(0.99, 1.12, 1.45) * (0.36 + 0.64 * hemi);
    }
    let directional = beam + moon_fill * (0.14 + moon_diffuse) + flash;
    let direct_access = smoothstep(0.12, 0.82, sky_light);
    return cave + ambient + directional * direct_access + lamp + dynamic_light * 0.82 + vision;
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
        return mix(color, frame.fog_color, engine);
    }
    let twilight = exp(-abs(frame.sun_direction.y) * 9.0);
    let layer = exp(-max(min(world_y, frame.camera_position.y) - 61.0, 0.0) * 0.022);
    let uphill = 1.0 / (1.0 + abs(position.y) * 0.009);
    let outdoor = smoothstep(0.21, 0.72, frame.eye_light_smooth.y);
    let inland = smoothstep(0.10, 0.91, frame.downfall);
    let density = (0.00052 + twilight * 0.00116 + frame.rain * 0.0061 + frame.thunder * 0.0025)
        * (0.34 + 0.66 * layer * uphill) * (0.8 + 0.30 * inland);
    let cave_density = 0.00037 + 0.00045 * exp(-max(0.0, world_y + 10.0) * 0.034);
    let haze = 1.0 - exp(-distance * mix(cave_density, density, outdoor));
    let cave_warmth = vec3<f32>(0.020, 0.012, 0.008) * frame.eye_light_smooth.x;
    let cave_air = vec3<f32>(0.0045, 0.0055, 0.0075) + cave_warmth;
    let sky_air = overworld_air(ray, orbit);
    // At the render-distance edge fog takes the sky color even in a dark interior.
    let fog_color = mix(cave_air, sky_air, max(outdoor, engine));
    return mix(color, fog_color, max(haze, engine));
}
