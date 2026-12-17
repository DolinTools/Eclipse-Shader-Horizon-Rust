// The shadow camera follows Horizon's sun. Convert one block of lateral
// motion toward the tilted Eclipse sun into a step in shadow clip space.
// This is constant along each view ray, including the reflection probe.
fn shaft_step(light: vec3<f32>) -> vec3<f32> {
    let alignment = dot(light, frame.light_direction);
    if frame.has_shadow == 0u || !iris_sun_path || light.y <= 0.035 ||
            alignment <= 0.77 || alignment >= 0.9998 {
        return vec3<f32>(0.0);
    }
    let axis = (frame.shadow_view_proj * vec4<f32>(light, 0.0)).xyz;
    let stride = 0.84 * inverseSqrt(max(0.0025, 1.0 - alignment * alignment));
    let reach = min(56.0, 18.0 / max(0.15, light.y));
    return axis * clamp(stride, 0.50, reach / 5.0);
}

fn shaft_visibility(position: vec3<f32>, advance: vec3<f32>) -> vec3<f32> {
    if frame.has_shadow == 0u {
        return vec3<f32>(1.0);
    }
    let clip = (frame.shadow_view_proj * vec4<f32>(position, 1.0)).xyz;
    let p = vec3<f32>(shadow_distort(clip.xy) * vec2<f32>(0.5, -0.5) + 0.5, clip.z);
    let edge = max(abs(p.x - 0.5), abs(p.y - 0.5));
    if edge >= 0.49 || p.z <= 0.0 || p.z >= 1.0 {
        return vec3<f32>(1.0);
    }
    var solid = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z - 0.0003);
    if advance.z < 0.0 {
        // The sparse pattern spans the crown of a tree. Higher shadow
        // resolutions can resolve the gaps between the five denser taps.
        let detailed = shadow_detail >= 3u;
        let count = select(3u, 5u, detailed);
        for (var i = 0u; i < count && solid > 0.04; i++) {
            let u = f32(i);
            let t = select(0.65 + u * (0.99 + u * 0.34), u + 0.75, detailed);
            let test = clip + advance * t;
            if test.z <= 0.0 { break; }
            let at = shadow_distort(test.xy) * vec2<f32>(0.5, -0.5) + 0.5;
            if any(at <= vec2<f32>(0.0)) || any(at >= vec2<f32>(1.0)) { break; }
            solid = min(solid, textureSampleCompareLevel(shadow_map, shadow_sampler, at, test.z - 0.0003));
        }
    }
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

// The same two slices of Eclipse's 512-square noise atlas as the original fog.
fn fog_sample(position: vec3<f32>) -> f32 {
    let pos = position * vec3<f32>(1.0 / 36.0, 1.0 / 18.0, 1.0 / 36.0);
    let cell = floor(pos);
    let f = fract(pos);
    let h = f * f * (3.0 - 2.0 * f);
    let uv = (cell.xz + h.xz + vec2<f32>(0.0, 193.0 * cell.y)) / 512.0;
    let samples = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv, 0.0).gr;
    return mix(samples.x, samples.y, h.y);
}

fn fog_profiles() -> vec2<f32> {
    let t = frame.day_time * 12.0;
    let weights = vec4<f32>(
        saturate(t - 11.0) + saturate(1.0 - t),
        saturate(t) * saturate(6.0 - t),
        saturate(t - 5.0) * saturate(7.0 - t),
        saturate(t - 6.5) * saturate(11.5 - t));
    return vec2<f32>(dot(weights, vec4<f32>(0.01, 0.01, 0.05, 0.20)),
                     dot(weights, vec4<f32>(0.05, 0.01, 0.01, 0.05)));
}

fn fog_density(world: vec3<f32>, gradients: vec2<f32>, wet: f32) -> f32 {
    let height = max(0.0, world.y - 63.0);
    let base = exp2(-0.15 * height);
    let rainy = wet * (0.0085 * exp2(-0.001 * height) + exp2(-0.06 * height));
    var cloud = 0.0;
    if height < 165.0 && gradients.y > 0.0 {
        let shape = saturate((0.4 - fog_sample(world * vec3<f32>(24.0, 1.0, 24.0))) * 2.0);
        if shape > 0.0 {
            let erosion = 1.0 - fog_sample(world * vec3<f32>(200.0, 200.0 / 48.0, 200.0) - 200.0 * shape);
            cloud = max(0.0, shape - erosion * 0.4) * exp(-0.05 * max(0.0, height - 20.0));
        }
    }
    return dot(gradients, vec2<f32>(base, cloud)) + rainy;
}

// Both the camera image and the reflection hemisphere see the same air.
// The sky probe accumulates six logarithmic intervals across frames. The
// direct view resolves twelve and may add weather and handheld light.
fn overworld_volume(
    near_point: vec3<f32>, ray: vec3<f32>, limit: f32, jitter: f32,
    orbit: EclipseOrbit, dust: f32, snow: f32, torch_beam: f32, probe: bool,
) -> vec4<f32> {
    let sun = eclipse_sun_direction();
    let sun_up = saturate(sun.y / 0.04);
    let sunlight = textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb
        * (sun_up * sun_up * solar_visibility(orbit));
    let moonlight = CLOUD_MOON_TINT * 0.009375 * eclipse_moon_phase(orbit)
        * smoothstep(-0.08, 0.03, orbit.moon.y);
    let source = select(orbit.moon, sun, sun.y > 0.0);
    let shadow_step = shaft_step(source);
    let mu = clamp(dot(ray, source), -1.0, 1.0);
    let mie_phase = fog_phase(mu);
    let rayleigh_phase = (0.28 + 0.10 * mu) / PI;
    let down = saturate(0.5 - 0.5 * ray.y);
    let sky_phase = 0.5 + 2.0 * pow(1.0 - down * down, 5.0);
    let main = (sunlight + moonlight) * mie_phase;
    let flash = select(0.0, 1.0, textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5);
    let ambient = textureLoad(lightning_state, vec2<i32>(3, 0), 0).rgb;
    let average = textureLoad(lightning_state, vec2<i32>(1, 0), 0).rgb * 0.75;
    let eye = saturate(frame.eye_light_smooth.y);
    let light_level = eye * eye * eye;
    let minimum = 0.0005 + 0.0003 * eye + 0.02 * frame.night_vision;
    let sky_fill = (ambient + minimum) * sky_phase + vec3<f32>(0.54, 0.65, 1.0) * (0.16 * flash);
    let outdoor = smoothstep(0.02, 0.52, eye);
    let wet = select(0.0, 0.15 * frame.rain * (1.0 + frame.thunder), frame.precipitation == 1u);
    let profiles = fog_profiles();
    let segment_growth = select(1.22118855, 1.49130148, probe); // 11^(1/12) or 11^(1/6)
    let segment_sample = pow(segment_growth, jitter);
    let step_scale = limit * 0.1;
    let blizzard_color = mix(vec3<f32>(0.075, 0.098, 0.14), vec3<f32>(0.48, 0.59, 0.69), daylight() * 0.72);
    let dust_color = vec3<f32>(0.59, 0.36, 0.17) * (0.20 + 0.67 * daylight());
    var result = vec3<f32>(0.0);
    var transmittance = 1.0;
    var segment = 1.0;
    var air = vec3<f32>(1.0);
    let strength = shafts_strength / 0.65;
    for (var i = 0u; i < 12u; i += 1u) {
        if probe && i >= 6u {
            break;
        }
        let u = (segment * segment_sample - 1.0) * 0.1;
        let step = segment * (segment_growth - 1.0) * step_scale;
        let point = near_point + ray * (limit * u);
        let world = frame.camera_position + point;
        let height = max(0.0, world.y - 63.0);
        let near_ground = exp2(-height * 0.047);
        if strength > 0.0 && outdoor > 0.0 {
            let ds = step * (strength * 0.125);
            let density = fog_density(world, profiles, wet) * outdoor;
            let fog_t = exp(-density * ds);
            // Sample at each position. Interpolation between only the camera
            // and the ray endpoint projected a hard stripe through the sky.
            var direct = vec3<f32>(0.0);
            if source.y > 0.0 && dot(main, LUMA) > 0.000001 {
                direct = main * shaft_visibility(point, shadow_step) * cloud_sun_transmission(world, source);
            }
            result += (direct + sky_fill) * ((1.0 - fog_t) * transmittance);
            transmittance *= mix(1.0, fog_t, light_level);
            let planet = 1.0 - smoothstep(500.0, 501.0, point.y);
            let mass = exp2(-height * vec2<f32>(6.0 / 8000.0, 7.0 / 1200.0)) * (192.0 * planet);
            let r = ECLIPSE_RAYLEIGH * (0.001 * mass.x);
            let m = 0.000003 * (mass.y + density * 300.0);
            let extinction = r + m;
            let air_t = exp(-extinction * ds);
            let dry = direct * (rayleigh_phase * r + mie_phase * m)
                + average * extinction * (light_level * 0.99 + 0.01);
            result += dry * outdoor * (1.0 - air_t) * air / (extinction + 0.000001);
            air *= air_t * fog_t;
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
        transmittance *= 1.0 - weather_opacity;
        if transmittance < 0.01 {
            break;
        }
        segment *= segment_growth;
    }
    return vec4<f32>(result, transmittance);
}
