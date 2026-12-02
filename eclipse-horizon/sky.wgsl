const ECLIPSE_SUN_EDGE = 0.02979;
const ECLIPSE_SUN_CORE = 0.02048;
const ECLIPSE_MOON_EDGE = 0.03464;

fn star_rotation(ray: vec3<f32>) -> vec3<f32> {
    let angle = TAU * frame.day_time + f32(frame.moon_phase) * 0.0172;
    let s = sin(angle);
    let c = cos(angle);
    return vec3<f32>(ray.x * c + ray.z * s, ray.y, ray.z * c - ray.x * s);
}

fn solar_disk(distance: f32) -> f32 {
    let limb = 1.0 - smoothstep(ECLIPSE_SUN_CORE, ECLIPSE_SUN_EDGE, distance);
    return limb * limb * limb;
}

fn eclipse_corona(ray: vec3<f32>, sun_dist: f32, moon_dist: f32, orbit: EclipseOrbit) -> vec3<f32> {
    let sun = frame.sun_direction;
    let right = -tangent_to(sun);
    let up = cross(sun, right);
    let offset = ray - sun;
    let uv = vec2<f32>(dot(offset, right), -dot(offset, up) * (2.0 / 1.96)) / 0.11317
        + vec2<f32>(0.50, 0.505);
    let photo = textureSampleLevel(solar_corona, solar_corona_sampler, clamp(uv, vec2<f32>(0.0), vec2<f32>(1.0)), 0.0).rgb;
    let polar = atan2(dot(offset, up), dot(offset, right));
    let pennants = 0.67 + 0.22 * cos(polar * 6.0 + 0.8) + 0.11 * cos(polar * 13.0 - 0.7);
    let outer = max(0.0, moon_dist - ECLIPSE_MOON_EDGE);
    let atmosphere = exp(-outer * (49.0 + pennants * 38.0)) * pennants;
    let limb = exp(-abs(moon_dist - ECLIPSE_MOON_EDGE) * 620.0);
    let shape = 1.0 - smoothstep(0.070, 0.132, sun_dist);
    return orbit.totality * (pow(max(photo, vec3<f32>(0.0)), vec3<f32>(4.8)) * 4.55 * shape
        + vec3<f32>(1.0, 0.83, 0.61) * (atmosphere * 0.47 + limb * 1.26));
}

fn lunar_albedo_lit(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let right = tangent_to(orbit.moon);
    let up = cross(orbit.moon, right);
    let uv_disk = vec2<f32>(dot(ray, right), dot(ray, up)) / ECLIPSE_MOON_EDGE;
    let face = sqrt(max(0.0, 1.0 - dot(uv_disk, uv_disk)));
    let sphere = unit(right * uv_disk.x + up * uv_disk.y - orbit.moon * face);
    let sphere_uv = vec2<f32>(atan2(-uv_disk.x, max(face, 0.00001)) / TAU + 0.5,
        0.5 - asin(clamp(uv_disk.y, -1.0, 1.0)) / PI);
    let moon_photo = textureSampleLevel(lunar_albedo, lunar_albedo_sampler, sphere_uv, 0.0).rgb;
    let relief = textureSampleLevel(lunar_normal, lunar_normal_sampler, sphere_uv, 0.0).rgb * 2.0 - 1.0;
    let tangent = unit(-right * max(face, 0.001) - orbit.moon * uv_disk.x);
    let bitangent = unit(cross(sphere, tangent));
    let normal = unit(tangent * relief.x + bitangent * relief.y + sphere * max(relief.z, 0.14));
    let sun = frame.sun_direction;
    let terminator = smoothstep(-0.17, 0.13, dot(sphere, sun));
    let rock = smoothstep(-0.35, 0.65, dot(normal, sun));
    let earthshine = 0.018 * (1.0 - orbit.totality) * (1.0 - daylight());
    let transmission = eclipse_solar_transmission(orbit.moon.y);
    let glow = vec3<f32>(0.91, 0.97, 1.0) * (earthshine + 5.1 * terminator * rock);
    return pow(max(moon_photo, vec3<f32>(0.0)), vec3<f32>(2.2)) * glow * transmission;
}

fn celestial(ray: vec3<f32>, sky_color: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let sun = frame.sun_direction;
    let sun_delta = ray - sun;
    let moon_delta = ray - orbit.moon;
    let sun_dist_sq = dot(sun_delta, sun_delta);
    let moon_dist_sq = dot(moon_delta, moon_delta);
    let night = 1.0 - smoothstep(-0.34, -0.06, sun.y);
    let altitude = smoothstep(15000.0, 61000.0, frame.camera_position.y);
    let stars = max(max(night, orbit.totality * 0.59), altitude);
    var color = sky_color;
    if stars > 0.001 && ray.y > 0.008 {
        color += stars_on_sphere(star_rotation(ray)) * 0.87 * stars;
    }

    let sun_height = smoothstep(-0.035, 0.035, sun.y);
    if sun_dist_sq < ECLIPSE_SUN_EDGE * ECLIPSE_SUN_EDGE && sun_height > 0.001 {
        let sun_dist = sqrt(sun_dist_sq);
        let warm_edge = mix(vec3<f32>(1.0, 0.64, 0.32), vec3<f32>(1.0, 0.95, 0.87),
            saturate(1.0 - sun_dist / ECLIPSE_SUN_EDGE));
        color += solar_disk(sun_dist) * warm_edge * eclipse_solar_transmission(sun.y) * 24.0 * sun_height;
    }
    if orbit.totality > 0.001 && sun_dist_sq < 0.133 * 0.133 {
        color += eclipse_corona(ray, sqrt(sun_dist_sq), sqrt(moon_dist_sq), orbit);
    }

    let moon_height = smoothstep(-0.035, 0.04, orbit.moon.y);
    if moon_dist_sq < ECLIPSE_MOON_EDGE * ECLIPSE_MOON_EDGE && moon_height > 0.001 {
        let moon_disk = (1.0 - smoothstep(ECLIPSE_MOON_EDGE - 0.0019, ECLIPSE_MOON_EDGE, sqrt(moon_dist_sq))) * moon_height;
        color = mix(color, lunar_albedo_lit(ray, orbit), moon_disk);
    }
    return mix(color, sky_color, frame.rain * 0.97);
}

fn aurora(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let dark = 1.0 - smoothstep(-0.28, -0.06, frame.sun_direction.y);
    let cold = mix(0.31, 1.0, 1.0 - smoothstep(0.04, 0.56, frame.temperature));
    let moon = 1.0 - eclipse_moon_phase(orbit) * smoothstep(-0.02, 0.19, orbit.moon.y) * 0.78;
    let north = smoothstep(-0.29, 0.60, -ray.z);
    let visibility = dark * cold * moon * north * (1.0 - frame.rain);
    if visibility < 0.006 || ray.y <= 0.022 {
        return vec3<f32>(0.0);
    }

    let azimuth = atan2(ray.x, -ray.z);
    let origin = vec2<f32>(azimuth * 0.69, ray.y * 1.31);
    let clock = frame.time * 0.031;
    let noise = textureSampleLevel(cloud_noise, cloud_noise_sampler, origin * 0.115 + clock * 0.021, 0.0).rg - 0.5;
    var accumulated = vec3<f32>(0.0);
    for (var i = 0u; i < 6u; i += 1u) {
        let depth = f32(i) / 5.0;
        let angle = azimuth + depth * (0.12 + 0.14 * noise.x);
        let wave = sin(angle * 5.1 + clock + sin(angle * 8.3 - clock * 0.58) * 0.82);
        let foot = 0.14 + depth * 0.14 + wave * 0.065 + noise.y * 0.032;
        let h = ray.y - foot;
        let ribbon = smoothstep(-0.018, 0.028, h) * exp(-max(h, 0.0) * (7.0 + depth * 3.1));
        let fold = sin(angle * 53.7 + wave * 13.8 + ray.y * 6.8 + depth * 4.3 + clock * 1.4);
        let threads = 0.24 + 0.76 * pow(0.5 + 0.5 * fold, 3.0);
        let green = vec3<f32>(0.03, 0.43, 0.219) * (1.0 - smoothstep(0.011, 0.245, h));
        let violet = vec3<f32>(0.24, 0.061, 0.41) * smoothstep(0.028, 0.22, h);
        let fringe = vec3<f32>(0.091, 0.10, 0.33) * exp(-abs(h - 0.015) * 27.4);
        accumulated += ribbon * threads * exp(-depth * 0.91) * (green + violet + fringe);
    }
    return accumulated * visibility * smoothstep(0.023, 0.15, ray.y) * 0.53;
}

fn rainbow_spectrum(hue: f32) -> vec3<f32> {
    let shift = vec3<f32>(0.0, 4.0 / 6.0, 2.0 / 6.0);
    let bands = abs(fract(vec3<f32>(hue) + shift) * 6.0 - 3.0);
    return clamp(bands - 1.0, vec3<f32>(0.0), vec3<f32>(1.0));
}

fn rainbow(ray: vec3<f32>) -> vec3<f32> {
    let after_rain = smoothstep(0.08, 0.37, frame.wetness) * (1.0 - frame.rain);
    let sun_y = frame.sun_direction.y;
    let light = smoothstep(0.025, 0.10, sun_y) * (1.0 - smoothstep(0.49, 0.69, sun_y));
    if after_rain * light < 0.001 || ray.y < 0.0 {
        return vec3<f32>(0.0);
    }
    let from_antisolar = dot(-frame.sun_direction, ray);
    // The original primary bow occupies 42–44° around the antisolar point.
    let band = smoothstep(0.71934, 0.73135, from_antisolar)
        * (1.0 - smoothstep(0.73135, 0.74314, from_antisolar));
    let hue = smoothstep(0.71934, 0.75011, from_antisolar);
    let mist = 0.67 + 0.33 * smoothstep(0.19, 0.82, frame.downfall);
    let terrain_fade = smoothstep(0.0, 0.065, ray.y) * smoothstep(0.21, 0.75, frame.eye_light_smooth.y);
    return rainbow_spectrum(hue) * (band * after_rain * light * mist * terrain_fade * 0.26);
}

fn sky(input: SkyInput) -> vec4<f32> {
    let ray = input.direction;
    if frame.dimension != 0 {
        return input.color;
    }
    let orbit = eclipse_orbit(eclipse_mode);
    let air = eclipse_atmosphere(ray, orbit) + eclipse_sun_aureole(ray, orbit);
    var color = celestial(ray, air, orbit);
    let flashed = textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5;
    if flashed {
        let glow = mix(0.24, 0.095, daylight()) * (0.72 + 0.28 * smoothstep(-0.08, 0.51, ray.y));
        color += vec3<f32>(0.58, 0.73, 1.0) * glow;
    }
    if aurora_on {
        color += aurora(ray, orbit);
    }
    if clouds_on {
        let clip = frame.projection * frame.view * vec4<f32>(ray, 0.0);
        let uv = clip.xy / max(clip.w, 0.0001) * vec2<f32>(0.5, -0.5) + 0.5;
        let cloud = textureSampleLevel(cloud_view, cloud_noise_sampler, cloud_texture_uv(uv), 0.0);
        color = color * (1.0 - cloud.a) + cloud.rgb;
    }
    if rainbow_on {
        color += rainbow(ray) * solar_visibility(orbit);
    }
    return vec4<f32>(color, input.color.a);
}
