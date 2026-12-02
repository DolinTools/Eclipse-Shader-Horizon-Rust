fn fog_phase(cosine: f32) -> f32 {
    // Eclipse's forward phase combines a narrow peak and a broad scattering tail.
    let angle = clamp(0.5 - 0.5 * cosine, 0.001, 1.0);
    return 5.0 * (1.5 * exp2(-15.0 * pow(angle, 0.3)) + exp2(-6.25 * sqrt(angle)));
}

fn shaft_visibility(position: vec3<f32>) -> vec3<f32> {
    if frame.has_shadow == 0u {
        return vec3<f32>(1.0);
    }
    let p = shadow_position(position);
    let edge = max(abs(p.x - 0.5), abs(p.y - 0.5));
    if edge >= 0.49 || p.z <= 0.0 || p.z >= 1.0 {
        return vec3<f32>(1.0);
    }
    let solid = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z - 0.0003);
    var tint = vec3<f32>(1.0);
    if color_shadows && solid > 0.06 {
        let lit = textureSampleCompareLevel(shadow_map_translucent, shadow_sampler, p.xy, p.z - 0.0003);
        if lit < 0.98 {
            let size = vec2<i32>(textureDimensions(shadow_color));
            let uv = clamp(vec2<i32>(p.xy * vec2<f32>(size)), vec2<i32>(0), size - 1);
            let glass = textureLoad(shadow_color, uv, 0);
            tint = mix(tint, max(glass.rgb, vec3<f32>(0.10)), (1.0 - lit) * glass.a);
        }
    }
    return mix(tint * solid, vec3<f32>(1.0), smoothstep(0.41, 0.49, edge));
}

fn post(input: PostInput) -> vec4<f32> {
    if frame.eye_in != 0u || frame.blindness >= 0.8 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    if frame.dimension == 1 {
        return end_volume(input);
    }
    if frame.dimension == -1 {
        return nether_volume(input);
    }
    if frame.dimension != 0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let dust = select(0.0, smoothstep(0.27, 0.92, frame.thunder) * (1.0 - smoothstep(0.03, 0.22, frame.downfall)),
        dust_storms && frame.precipitation == 0u && frame.temperature > 0.84);
    let snow = select(0.0, smoothstep(0.24, 0.88, frame.rain) * (0.55 + 0.45 * frame.thunder),
        snow_storms && frame.precipitation == 2u);
    if shafts_strength <= 0.0 && dust <= 0.0 && snow <= 0.0 && !camera_torch {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let orbit = eclipse_orbit(eclipse_mode);
    let sun = frame.sun_direction;
    let sun_level = smoothstep(-0.085, 0.17, sun.y) * solar_visibility(orbit);
    let moon_level = 0.045 * (1.0 - daylight()) * smoothstep(0.01, 0.36, orbit.moon.y)
        * (0.5 - 0.5 * dot(sun, orbit.moon)) * (1.0 - frame.rain);
    let toward_sun = sun_level > moon_level;
    let source = select(orbit.moon, sun, toward_sun);
    let horizon_point = view_position(input.uv, max(input.depth, 0.00004));
    let near_point = view_position(input.uv, 0.5);
    let ray = unit(horizon_point - near_point);
    let mu = clamp(dot(ray, source), -1.0, 1.0);
    let mie_phase = fog_phase(mu);
    let rayleigh_phase = (0.28 + 0.10 * mu) / PI;
    let down = saturate(0.5 - 0.5 * ray.y);
    let skylight_phase = 0.5 + 2.0 * pow(1.0 - down * down, 5.0);
    let main = select(vec3<f32>(0.28, 0.46, 0.78) * moon_level,
        solar_color() * vec3<f32>(1.0, 0.96, 0.88) * (1.30 * sun_level), toward_sun);
    let flash = select(0.0, 1.0, textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5);
    let sky_fill = overworld_air(unit(vec3<f32>(ray.x, 0.34, ray.z)), orbit) * (0.15 * skylight_phase);
    let moist = 1.0 + 2.35 * frame.rain + 0.5 * frame.thunder;
    let outdoor = 0.13 + 0.87 * smoothstep(0.08, 0.70, frame.eye_light_smooth.y);
    let limit = min(length(horizon_point - near_point), max(60.0, min(frame.render_distance, 135.0)));
    let segment_growth = 1.1868255; // 11^(1/14)
    let jitter = 0.34 + 0.32 * hash21(floor(input.pixel));
    let segment_sample = mix(1.0, segment_growth, jitter);
    let step_scale = limit * 0.1;
    var cloud_near = 1.0;
    var cloud_far = 1.0;
    if toward_sun && shafts_strength > 0.0 && clouds_on {
        cloud_near = cloud_sun_transmission(frame.camera_position, sun);
        cloud_far = cloud_sun_transmission(frame.camera_position + ray * limit, sun);
    }
    let torch_beam = select(0.0, smoothstep(0.90, 0.985, dot(ray, -frame.view_inverse[2].xyz)), camera_torch);
    let blizzard_color = mix(vec3<f32>(0.075, 0.098, 0.14), vec3<f32>(0.48, 0.59, 0.69), daylight() * 0.72);
    let dust_color = vec3<f32>(0.59, 0.36, 0.17) * (0.20 + 0.67 * daylight());
    var result = vec3<f32>(0.0);
    var transmittance = 1.0;
    var segment = 1.0;
    for (var i = 0u; i < 14u; i += 1u) {
        let u = (segment * segment_sample - 1.0) * 0.1;
        let step = segment * (segment_growth - 1.0) * step_scale;
        let point = near_point + ray * (limit * u);
        let altitude = frame.camera_position.y + point.y;
        let near_ground = exp2(-max(0.0, altitude - 63.0) * 0.047);
        let spread = step * (0.00065 + near_ground * 0.0028) * moist * outdoor;
        let opacity = 1.0 - exp(-spread * shafts_strength);
        if opacity > 0.0 {
            let visible = shaft_visibility(point) * mix(cloud_near, cloud_far, u);
            let light = main * visible;
            let lighting = light * (0.66 * mie_phase) + sky_fill * (1.0 + 0.48 * frame.rain)
                + vec3<f32>(0.54, 0.65, 1.0) * (0.16 * flash);
            result += lighting * transmittance * opacity;
            // Dry-air haze is additive, while droplets also absorb the scene behind.
            let dry_rayleigh = vec3<f32>(0.00012, 0.00026, 0.00049) * rayleigh_phase;
            let dry_mie = vec3<f32>(0.00048, 0.00045, 0.00040) * (mie_phase * mie_phase);
            result += light * (dry_rayleigh + dry_mie) * (step * shafts_strength * outdoor * transmittance);
        }
        var weather_opacity = 0.0;
        if dust + snow > 0.0 {
            let world = frame.camera_position + point;
            let gust = 0.69 + 0.31 * sin(dot(world, vec3<f32>(0.079, 0.031, 0.043)) - frame.time * 1.32);
            let crossing = step * gust * outdoor;
            let sand_amount = 1.0 - exp(-crossing * dust * (0.007 + 0.026 * near_ground));
            let snow_amount = 1.0 - exp(-crossing * snow * (0.006 + 0.009 * near_ground));
            result += (dust_color * sand_amount + blizzard_color * snow_amount) * transmittance;
            weather_opacity = sand_amount + snow_amount;
        }
        if torch_beam > 0.0 && u * limit < torch_reach {
            let distance = length(point);
            let torch = torch_beam * exp2(-distance * 0.29) * step * (0.009 + 0.027 * frame.rain);
            result += vec3<f32>(1.0, 0.78, 0.55) * transmittance * torch;
        }
        transmittance *= (1.0 - opacity * 0.74) * (1.0 - weather_opacity);
        if transmittance < 0.01 {
            break;
        }
        segment *= segment_growth;
    }
    return vec4<f32>(result, transmittance);
}
