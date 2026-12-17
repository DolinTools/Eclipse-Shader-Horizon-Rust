// Angular radii from sky_gradient.glsl. The inner and outer Sun factors
// are 2.2 and 3.2 times 0.00930841686 radians, the Moon uses setting 4.5.
const ECLIPSE_SUN_EDGE = 0.02978693;
const ECLIPSE_SUN_CORE = 0.02047852;
const ECLIPSE_MOON_EDGE = 0.03000113;

fn star_rotation(ray: vec3<f32>) -> vec3<f32> {
    let angle = TAU * frame.day_time;
    let axis = vec3<f32>(0.0, -0.573576436, 0.819152044);
    let c = cos(angle);
    return ray * c + cross(ray, axis) * sin(angle) + axis * dot(axis, ray) * (1.0 - c);
}

fn solar_disk(distance_squared: f32) -> f32 {
    // Squared chord length is linear in 1 - cos(angle), avoiding cancellation
    // in the narrow transition along the limb.
    let limb = 1.0 - smoothstep(ECLIPSE_SUN_CORE * ECLIPSE_SUN_CORE,
        ECLIPSE_SUN_EDGE * ECLIPSE_SUN_EDGE, distance_squared);
    return limb * limb * limb;
}

fn eclipse_corona(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let sun = eclipse_sun_direction();
    let right = -tangent_to(sun);
    let up = cross(sun, right);
    let offset = ray - sun;
    let uv = vec2<f32>(dot(offset, right), -dot(offset, up) * (2.0 / 1.96)) / 0.113152
        + vec2<f32>(0.50, 0.505);
    if any(uv <= vec2<f32>(0.0)) || any(uv >= vec2<f32>(1.0)) {
        return vec3<f32>(0.0);
    }
    let photo = textureSampleLevel(solar_corona, solar_corona_sampler, uv, 0.0).rgb;
    let alignment = 1.0 - smoothstep(0.0002, 0.004, length(sun - orbit.moon));
    return photo * photo * photo * photo * photo * (0.5 * alignment);
}

fn lunar_albedo_lit(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    let right = -tangent_to(orbit.moon);
    let up = cross(orbit.moon, right);
    let disk = vec2<f32>(dot(ray, right), -dot(ray, up)) / ECLIPSE_MOON_EDGE;
    let face = sqrt(max(0.0, 1.0 - dot(disk, disk)));
    let sphere = unit(right * disk.x - up * disk.y - orbit.moon * face);
    let uv = vec2<f32>(atan2(disk.x, max(face, 1e-5)) / TAU + 0.5, acos(clamp(disk.y, -1.0, 1.0)) / PI);
    let albedo = textureSampleLevel(lunar_albedo, lunar_albedo_sampler, uv, 0.0).rgb;
    let relief = textureSampleLevel(lunar_normal, lunar_normal_sampler, uv, 0.0).rgb * 2.0 - 1.0;
    let normal = unit(right * relief.x + up * relief.y + sphere * relief.z);
    let sun = eclipse_sun_direction();
    let phase = smoothstep(-0.25, 0.12, dot(sphere, sun)) * smoothstep(-0.5, 0.5, dot(normal, sun));
    let horizon = 1.0 - smoothstep(-0.03, 0.08, orbit.moon.y);
    let red_shift = 1.0 - vec3<f32>(0.0, 0.5, 0.7) * saturate((0.75 - 0.25 * disk.y) * horizon);
    let limb = pow(saturate(1.0 - dot(disk, disk)), 0.15);
    // 12 * moon_illuminance / 750, at the 8000 K preset.
    return pow(albedo * red_shift * phase, vec3<f32>(3.2)) * CLOUD_MOON_TINT * (9.6 * limb);
}

fn celestial(ray: vec3<f32>, sky_color: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    if ray.y <= -0.025 {
        return sky_color;
    }
    let sun = eclipse_sun_direction();
    let sun_delta = ray - sun;
    let moon_delta = ray - orbit.moon;
    let sun_dist_sq = dot(sun_delta, sun_delta);
    let moon_dist_sq = dot(moon_delta, moon_delta);
    let altitude = saturate((frame.camera_position.y - 15000.0) / 45000.0);
    let stars = mix(saturate(-sun.y * 2.0), 1.0, altitude);
    var background = vec3<f32>(0.0);
    if stars > 0.001 {
        background += vec3<f32>(10.0 * eclipse_stars(star_rotation(ray)) * stars);
    }

    if sun_dist_sq < ECLIPSE_SUN_EDGE * ECLIPSE_SUN_EDGE {
        let direct = textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb;
        background += direct * (solar_disk(sun_dist_sq) * (0.62 / 0.0008821203));
    }
    if orbit.totality > 0.001 && sun_dist_sq < 0.081 * 0.081 {
        background += eclipse_corona(ray, orbit);
    }

    if moon_dist_sq < ECLIPSE_MOON_EDGE * ECLIPSE_MOON_EDGE {
        let disk = 1.0 - smoothstep(ECLIPSE_MOON_EDGE - 0.0006, ECLIPSE_MOON_EDGE, sqrt(moon_dist_sq));
        background = mix(background, lunar_albedo_lit(ray, orbit), disk);
    }
    let elevation = saturate(ray.y + 0.025);
    let visible = 1.0 - exp2(-50.0 * elevation * elevation);
    // The intervening atmosphere is visible even over the lunar silhouette.
    return sky_color + background * visible * (1.0 - frame.rain * 0.97);
}


fn rainbow_spectrum(hue: f32) -> vec3<f32> {
    let shift = vec3<f32>(0.0, 4.0 / 6.0, 2.0 / 6.0);
    let bands = abs(fract(vec3<f32>(hue) + shift) * 6.0 - 3.0);
    return clamp(bands - 1.0, vec3<f32>(0.0), vec3<f32>(1.0));
}

fn rainbow(ray: vec3<f32>) -> vec3<f32> {
    let after_rain = smoothstep(0.08, 0.37, frame.wetness) * (1.0 - frame.rain);
    let sun = eclipse_sun_direction();
    let light = smoothstep(0.025, 0.10, sun.y);
    if after_rain * light < 0.001 || ray.y < 0.0 || frame.eye_in != 0u {
        return vec3<f32>(0.0);
    }
    let from_antisolar = dot(-sun, ray);
    if from_antisolar < 0.7193398 || from_antisolar > 0.7431449 {
        return vec3<f32>(0.0);
    }
    let angle = degrees(acos(from_antisolar));
    let band = smoothstep(42.0, 43.0, angle) * (1.0 - smoothstep(43.0, 44.0, angle));
    let hue = 1.0 - smoothstep(41.4, 44.0, angle);
    let height = frame.camera_position.y + ray.y * 700.0;
    let below_clouds = 1.0 - smoothstep(ECLIPSE_CLOUD_SMALL.x, ECLIPSE_CLOUD_SMALL.y, height);
    let outdoors = smoothstep(0.21, 0.75, frame.eye_light_smooth.y);
    return rainbow_spectrum(hue) * (band * after_rain * light * below_clouds * outdoors * 0.25);
}

fn sky_cloud_tap(pixel: vec2<f32>, size: vec2<f32>) -> vec4<f32> {
    let uv = clamp(pixel, vec2<f32>(0.5), size - 0.5) / CLOUD_ATLAS_SIZE;
    return textureSampleLevel(cloud_view, cloud_noise_sampler, uv, 0.0);
}

fn sky_clouds(uv: vec2<f32>) -> vec4<f32> {
    let size = cloud_grid_size();
    let pixel = clamp(uv * size, vec2<f32>(0.5), size - 0.5);
    if cloud_quality == 0u {
        return sky_cloud_tap(pixel, size);
    }
    // A cubic B-spline can be reconstructed exactly from four bilinear
    // samples. Its positive weights preserve premultiplied HDR radiance
    // and opacity along the edge of a cloud in front of the sun.
    let origin = floor(pixel - 0.5) + 0.5;
    let f = pixel - origin;
    let one_minus = 1.0 - f;
    let w0 = one_minus * one_minus * one_minus / 6.0;
    let w1 = (4.0 - f * f * (6.0 - 3.0 * f)) / 6.0;
    let w3 = f * f * f / 6.0;
    let low = w0 + w1;
    let high = 1.0 - low;
    let p0 = origin - w0 / low;
    let p1 = origin + 1.0 + w3 / high;
    let a = mix(sky_cloud_tap(p0, size), sky_cloud_tap(vec2<f32>(p1.x, p0.y), size), high.x);
    let b = mix(sky_cloud_tap(vec2<f32>(p0.x, p1.y), size), sky_cloud_tap(p1, size), high.x);
    return mix(a, b, high.y);
}

fn sky(input: SkyInput) -> vec4<f32> {
    let ray = input.direction;
    if frame.dimension != 0 {
        return input.color;
    }
    let orbit = eclipse_orbit(eclipse_mode);
    let air = eclipse_atmosphere(ray, orbit);
    var color = celestial(ray, air, orbit);
    let flashed = textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5;
    if flashed {
        let glow = mix(0.24, 0.095, daylight()) * (0.72 + 0.28 * smoothstep(-0.08, 0.51, ray.y));
        color += vec3<f32>(0.58, 0.73, 1.0) * glow;
    }
    if (clouds_on || eclipse_aurora_amount(orbit) > 0.0)
        && (ray.y >= -0.031 || frame.camera_position.y >= ECLIPSE_CLOUD_SMALL.x) {
        let clip = frame.projection * frame.view * vec4<f32>(ray, 0.0);
        let uv = clip.xy / max(clip.w, 0.0001) * vec2<f32>(0.5, -0.5) + 0.5;
        let cloud = sky_clouds(uv);
        color = color * (1.0 - cloud.a) + cloud.rgb;
    }
    if rainbow_on {
        color += rainbow(ray) * solar_visibility(orbit);
    }
    return vec4<f32>(color, input.color.a);
}
