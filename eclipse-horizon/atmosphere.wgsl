// Lengths in this atmosphere are kilometres. The density heights and planet
// radius match the Rayleigh/Mie atmosphere used by Eclipse.
const ECLIPSE_PLANET_RADIUS = 6731.0;
const ECLIPSE_RAYLEIGH = vec3<f32>(0.0058, 0.0135, 0.0331);
const ECLIPSE_MIE = vec3<f32>(0.0031, 0.0031, 0.0030);
const ECLIPSE_OZONE = vec3<f32>(0.00041, 0.00128, 0.00010);
const ECLIPSE_CLOUD_SMALL = vec2<f32>(250.0, 380.0);
const ECLIPSE_CLOUD_LARGE = vec2<f32>(400.0, 680.0);

fn eclipse_airmass(cosine: f32, scale: f32) -> f32 {
    let up = max(cosine, 0.0);
    return 2.0 * scale / (up + sqrt(up * up + 2.0 * scale / ECLIPSE_PLANET_RADIUS));
}

fn eclipse_solar_transmission(cosine: f32) -> vec3<f32> {
    let rayleigh = eclipse_airmass(cosine + 0.028, 6.85);
    let mie = eclipse_airmass(cosine + 0.060, 0.84);
    let ozone = eclipse_airmass(cosine + 0.16, 17.0);
    return exp(-(ECLIPSE_RAYLEIGH * rayleigh + ECLIPSE_MIE * mie + ECLIPSE_OZONE * ozone));
}

fn eclipse_phase(cosine: f32, g: f32) -> f32 {
    let gg = g * g;
    let inverse = inverseSqrt(max(1.0 + gg - 2.0 * g * cosine, 0.0004));
    return (1.0 - gg) * inverse * inverse * inverse;
}

fn eclipse_direct_sun_tint(elevation: f32) -> vec3<f32> {
    let filtered = eclipse_solar_transmission(elevation + 0.075);
    return filtered / max(filtered.r, 0.001);
}

fn eclipse_sun_aureole(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let sun = frame.sun_direction;
    let alignment = dot(ray, sun);
    if alignment < 0.72 || sun.y < -0.13 {
        return vec3<f32>(0.0);
    }
    let height = smoothstep(-0.13, 0.09, sun.y);
    let broad = exp2(-53.0 * (1.0 - alignment));
    let near = exp2(-255.0 * (1.0 - alignment));
    let horizon = exp2(-max(sun.y, 0.0) * 3.1);
    return eclipse_direct_sun_tint(sun.y) * solar_visibility(orbit) * height
        * (broad * (0.20 + 0.28 * horizon) + near * (0.56 + 0.72 * horizon));
}

fn eclipse_moon_phase(orbit: EclipseOrbit) -> f32 {
    return saturate(0.5 - 0.5 * dot(orbit.moon, frame.sun_direction));
}

fn eclipse_atmosphere(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let sun = frame.sun_direction;
    let view_up = max(ray.y, 0.0);
    let sun_angle = clamp(dot(ray, sun), -1.0, 1.0);
    let day = daylight();
    let elevation = max(frame.camera_position.y - 300.0, 0.0) * 0.001;
    let rayleigh = ECLIPSE_RAYLEIGH * eclipse_airmass(view_up, 8.0) * exp(-elevation * 0.125);
    let mie = ECLIPSE_MIE * eclipse_airmass(view_up, 1.2) * exp(-elevation * 0.83) * (1.0 + 1.7 * frame.rain);
    let extinction = rayleigh + mie + ECLIPSE_OZONE * eclipse_airmass(view_up + 0.12, 10.0);
    let transmittance = exp(-extinction);
    let integral = (1.0 - transmittance) / max(extinction, vec3<f32>(0.0001));
    let sun_visible = smoothstep(-0.24, 0.045, sun.y) * solar_visibility(orbit);
    let moon_visible = (1.0 - day) * smoothstep(-0.06, 0.20, orbit.moon.y) * eclipse_moon_phase(orbit);
    let twilight = exp(-abs(sun.y + 0.022) * 6.8);
    var scattering = vec3<f32>(0.0);
    if sun_visible > 0.0 {
        let sun_sky = rayleigh * (0.75 + 0.75 * sun_angle * sun_angle)
            + mie * (0.42 * eclipse_phase(sun_angle, 0.76) + 0.12 * eclipse_phase(-sun_angle, 0.32));
        let multiple = mix(vec3<f32>(0.18, 0.29, 0.52), vec3<f32>(0.30, 0.16, 0.17),
            twilight * (1.0 - view_up));
        scattering = (sun_sky * eclipse_solar_transmission(sun.y) * 1.65 + rayleigh * multiple * 1.20) * sun_visible;
    }
    if moon_visible > 0.0 {
        let moon_angle = clamp(dot(ray, orbit.moon), -1.0, 1.0);
        let moon_sky = rayleigh * (0.52 + 0.52 * moon_angle * moon_angle)
            + mie * (0.14 * eclipse_phase(moon_angle, 0.71));
        scattering += moon_sky * vec3<f32>(0.068, 0.092, 0.16) * moon_visible;
    }
    var sky = integral * scattering;
    sky += vec3<f32>(0.0010, 0.0019, 0.0045) * (0.48 + 0.52 * transmittance);
    let sunset = pow(saturate(1.0 - abs(ray.y) * 3.6), 3.0) * twilight
        * (0.22 + 0.78 * saturate(sun_angle) * saturate(sun_angle));
    sky += vec3<f32>(0.43, 0.105, 0.028) * sunset * smoothstep(-0.24, 0.0, sun.y)
        * (1.0 - orbit.dimming * 0.84);
    let dusk_warmth = twilight * pow(saturate(sun_angle), 1.35) * exp(-view_up * 2.8);
    sky *= mix(vec3<f32>(1.0), vec3<f32>(1.09, 0.82, 0.57), dusk_warmth);
    sky += vec3<f32>(0.055, 0.019, 0.006) * exp(-view_up * 11.0) * orbit.totality;
    let overcast = mix(vec3<f32>(0.005, 0.007, 0.012), vec3<f32>(0.115, 0.135, 0.16), day);
    sky = mix(sky, overcast, frame.rain * 0.68);
    let ground = mix(1.0, 0.20 + 0.46 * day, smoothstep(0.01, 0.30, -ray.y));
    return sky * ground;
}

fn eclipse_cloud_wind() -> f32 {
    // Iris scales the world's tick clock by 1.2 / 24. The client provides the
    // day modulo the eight lunar phases so camera loads keep the same pattern.
    return (f32(frame.moon_phase) + frame.day_time) * 1200.0;
}

fn eclipse_cumulus_shape(world_xz: vec2<f32>, large: bool) -> f32 {
    let wind = eclipse_cloud_wind();
    let sample_pos = world_xz * 0.25;
    let coverage = 1.0 + (frame.rain + frame.thunder) * 0.4;
    var hole = 0.0;
    if large {
        let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            (sample_pos.yx + 3.0 * wind) / 10000.0, 0.0).b;
        let fine = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            (sample_pos.yx - 3.0 * wind) / 2500.0, 0.0).b;
        hole = broad * 0.70 + fine;
    } else {
        let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            (sample_pos + wind) / 5000.0, 0.0).b;
        let fine = 1.0 - textureSampleLevel(cloud_noise, cloud_noise_sampler,
            (sample_pos - wind) / 500.0, 0.0).r;
        hole = abs(broad - 0.60) + fine * fine;
    }
    return saturate((coverage - hole) * inverseSqrt(coverage));
}

fn eclipse_altostratus_shape(world_xz: vec2<f32>) -> f32 {
    let wind = eclipse_cloud_wind();
    let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler, (world_xz + 20.0 * wind) / 100000.0, 0.0).b;
    let detail_uv = (world_xz + vec2<f32>(-wind, wind) * 20.0) / 7500.0
        - vec2<f32>(1.0 - broad, -broad) * 0.2;
    let detail = 1.0 - textureSampleLevel(cloud_noise, cloud_noise_sampler, detail_uv, 0.0).b;
    let coverage = 0.6 + (frame.rain + frame.thunder) * 0.4;
    let holes = broad + detail * 0.4 * saturate(0.9 - broad);
    let shape = saturate((coverage - holes) * inverseSqrt(coverage));
    return shape * shape;
}

fn cloud_sun_transmission(position: vec3<f32>, ray: vec3<f32>) -> f32 {
    if !clouds_on || ray.y <= 0.06 || position.y >= ECLIPSE_CLOUD_LARGE.y {
        return 1.0;
    }
    let plane_distance = max(1.0, ray.y * 10.0);
    let ray_xz = ray.xz * 10.0 / plane_distance;
    let small_y = max(0.0, 307.0 - position.y);
    let large_y = max(0.0, 503.0 - position.y);
    let small = eclipse_cumulus_shape(position.xz + ray_xz * small_y, false);
    let large = eclipse_cumulus_shape(position.xz + ray_xz * large_y, true);
    let small_mask = (1.0 - smoothstep(300.0, ECLIPSE_CLOUD_SMALL.y, position.y))
        * smoothstep(0.16, 0.69, small) * 0.45;
    let large_mask = (1.0 - smoothstep(600.0, ECLIPSE_CLOUD_LARGE.y, position.y))
        * smoothstep(0.17, 0.62, large) * 0.47;
    return 1.0 - (small_mask + large_mask) * smoothstep(0.06, 0.20, ray.y);
}

fn eclipse_cloud_reflection(position: vec3<f32>, ray: vec3<f32>, orbit: EclipseOrbit) -> vec4<f32> {
    if !clouds_on || ray.y < 0.018 || position.y >= ECLIPSE_CLOUD_LARGE.y {
        return vec4<f32>(0.0);
    }
    // A projection of the two low layers fills the part of the reflected
    // hemisphere outside the main camera's cloud buffer.
    let lower = (286.0 - position.y) / ray.y;
    let higher = (480.0 - position.y) / ray.y;
    var opacity = 0.0;
    if lower > 0.0 && lower < 14000.0 {
        let shape = eclipse_cumulus_shape(position.xz + ray.xz * lower, false);
        opacity = smoothstep(0.16, 0.46, shape) * (1.0 - smoothstep(4200.0, 14000.0, lower)) * 0.83;
    }
    if higher > 0.0 && higher < 15000.0 && opacity < 0.82 {
        let shape = eclipse_cumulus_shape(position.xz + ray.xz * higher, true);
        opacity += (1.0 - opacity) * smoothstep(0.19, 0.37, shape)
            * (1.0 - smoothstep(5000.0, 15000.0, higher)) * 0.72;
    }
    let day = daylight();
    let alignment = saturate(dot(ray, frame.sun_direction));
    let ambient = mix(vec3<f32>(0.010, 0.017, 0.035), vec3<f32>(0.22, 0.24, 0.29), day);
    let rim = eclipse_direct_sun_tint(frame.sun_direction.y) * solar_visibility(orbit)
        * day * (0.34 + 0.88 * pow(alignment, 5.0)) * (1.0 - opacity * 0.72);
    return vec4<f32>((ambient + rim) * opacity, opacity);
}
