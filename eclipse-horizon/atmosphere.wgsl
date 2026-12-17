// Lengths in this atmosphere are kilometres. The density heights and planet
// radius match the Rayleigh/Mie atmosphere used by Eclipse.
const ECLIPSE_PLANET_RADIUS = 6731.0;
const ECLIPSE_RAYLEIGH = vec3<f32>(0.0058, 0.0135, 0.0331);
const ECLIPSE_MIE = vec3<f32>(0.003);
const ECLIPSE_OZONE = vec3<f32>(0.000180697, 0.000131605, 0.000007882);
const ECLIPSE_DAYLIGHT = vec3<f32>(1.0, 0.969764, 0.943603);
const ECLIPSE_CLOUD_SMALL = vec2<f32>(250.0, 380.0);
const ECLIPSE_CLOUD_LARGE = vec2<f32>(400.0, 680.0);

fn atmosphere_radius() -> f32 {
    return ECLIPSE_PLANET_RADIUS + 0.001 + max(frame.camera_position.y - 300.0, 0.0) * 0.001;
}

fn atmosphere_span(radius: f32, elevation: f32) -> vec2<f32> {
    let projection = elevation * radius;
    let outer = ECLIPSE_PLANET_RADIUS + 110.0;
    let inner = ECLIPSE_PLANET_RADIUS * 0.998;
    let shell = projection * projection + (outer - radius) * (outer + radius);
    let ground = projection * projection + (inner - radius) * (inner + radius);
    let near = max(0.0, -projection - sqrt(max(0.0, shell)));
    var far = max(near, sqrt(max(0.0, shell)) - projection);
    if ground > 0.0 && projection < 0.0 {
        far = max(near, -projection - sqrt(ground));
    }
    return vec2<f32>(near, far);
}

fn atmosphere_density(height: f32) -> vec3<f32> {
    let h = max(height, -20.0);
    // The upstream ozone curve is constant below its 35 km peak.
    return exp(vec3<f32>(-h / 8.0, -h / 1.2, -max(0.0, h - 35.0) / 15.0));
}

fn atmosphere_extinction(air: vec3<f32>) -> vec3<f32> {
    return ECLIPSE_RAYLEIGH * air.x + ECLIPSE_MIE * air.y + ECLIPSE_OZONE * air.z;
}

fn eclipse_phase(cosine: f32, g: f32) -> f32 {
    let gg = g * g;
    let inverse = inverseSqrt(max(1.0 + gg - 2.0 * g * cosine, 0.0004));
    return (1.0 - gg) * inverse * inverse * inverse;
}

fn eclipse_moon_phase(orbit: EclipseOrbit) -> f32 {
    return saturate(0.5 - 0.5 * dot(orbit.moon, eclipse_sun_direction()));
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

fn eclipse_layer_mask(altitude: f32, bounds: vec2<f32>) -> f32 {
    let t = saturate((altitude - bounds.x) / (bounds.y - bounds.x));
    let square = t * t;
    return 1.135 - min(exp(-0.5 * t), 1.0 - square * square * t);
}

fn cloud_sun_transmission(position: vec3<f32>, ray: vec3<f32>) -> f32 {
    if ray.y <= 0.0 {
        return 0.0;
    }
    let inverse_height = 1.0 / max(ray.y, 0.001);
    let surface = saturate((position.y + 100.0 - 10.0 * inverse_height) * 0.01);
    let fade = surface * (2.0 - surface);
    let planet = mix(fade * fade, 1.0, ray.y * ray.y);
    if !clouds_on || position.y >= 5005.0 || planet < 0.0001 {
        return planet;
    }
    // Eclipse's LOD-zero shadow projects the two cumulus layers at their
    // lower edges. Use the same density profile when the camera enters one.
    let direction = ray.xz * inverse_height;
    let wet = 0.1 * (frame.rain + frame.thunder);
    var density = 0.0;
    if position.y < ECLIPSE_CLOUD_SMALL.y {
        let p = position.xz + direction * max(270.0 - position.y, 0.0);
        let mask = eclipse_layer_mask(max(270.0, position.y), ECLIPSE_CLOUD_SMALL);
        density += max(0.0, eclipse_cumulus_shape(p, false) - mask) * (0.5 + wet);
    }
    if position.y < ECLIPSE_CLOUD_LARGE.y {
        let p = position.xz + direction * max(430.0 - position.y, 0.0);
        let mask = eclipse_layer_mask(max(430.0, position.y), ECLIPSE_CLOUD_LARGE);
        density += max(0.0, eclipse_cumulus_shape(p, true) - mask) * (0.6 + wet);
    }
    let upper = position.xz + direction * max(5000.0 - position.y, 0.0);
    density += eclipse_altostratus_shape(upper) * (0.10 * (1.0 - ray.y));
    return planet * exp(-200.0 * density * density);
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
    let sun = eclipse_sun_direction();
    let alignment = saturate(dot(ray, sun));
    let ambient = mix(vec3<f32>(0.002, 0.003, 0.005), vec3<f32>(0.22, 0.24, 0.29), day);
    let tint = mix(vec3<f32>(1.0, 0.55, 0.25), ECLIPSE_DAYLIGHT, smoothstep(0.01, 0.42, sun.y));
    let rim = tint * solar_visibility(orbit)
        * day * (0.34 + 0.88 * pow(alignment, 5.0)) * (1.0 - opacity * 0.72);
    return vec4<f32>((ambient + rim) * opacity, opacity);
}
