const CLOUD_PLANET = ECLIPSE_PLANET_RADIUS * 1000.0;
const CLOUD_STORM = vec2<f32>(600.0, 4600.0);
const CLOUD_ALTOSTRATUS = 5000.0;
const CLOUD_CIRRUS = 7000.0;

struct CloudLighting {
    sun: vec3<f32>,
    moon: vec3<f32>,
    light_dir: vec3<f32>,
    ambient: vec3<f32>,
    horizon: vec3<f32>,
    sun_phase: vec4<f32>,
    moon_phase: vec4<f32>,
    backscatter: vec2<f32>,
    flash: f32,
    aurora: vec3<f32>,
}

struct CloudTrace {
    color: vec4<f32>,
    depth: vec2<f32>,
    foreground: vec4<f32>,
}

fn cloud_layer_roots(altitude: f32, y: f32, layer: f32) -> vec2<f32> {
    let radius = CLOUD_PLANET + altitude;
    let b = radius * y;
    let c = (altitude - layer) * (2.0 * CLOUD_PLANET + altitude + layer);
    let discriminant = b * b - c;
    if discriminant < 0.0 {
        return vec2<f32>(-1.0);
    }
    let root = sqrt(discriminant);
    let farthest = -b - select(-root, root, b >= 0.0);
    let nearest = c / select(farthest, 1.0, abs(farthest) < 0.00001);
    return vec2<f32>(min(nearest, farthest), max(nearest, farthest));
}

fn cloud_layer_range(ray: vec3<f32>, bounds: vec2<f32>, horizon_limit: f32) -> vec2<f32> {
    let altitude = frame.camera_position.y;
    let lower = cloud_layer_roots(altitude, ray.y, bounds.x);
    let upper = cloud_layer_roots(altitude, ray.y, bounds.y);
    let ground = cloud_layer_roots(altitude, ray.y, 0.0).x;
    let farthest = min(horizon_limit, select(horizon_limit, ground, ground > 1.0));
    if altitude < bounds.x {
        return vec2<f32>(max(0.0, lower.y), min(upper.y, farthest));
    }
    if altitude > bounds.y {
        let exit = select(upper.y, lower.x, lower.x > upper.x);
        return vec2<f32>(max(0.0, upper.x), min(exit, farthest));
    }
    let exit = select(upper.y, lower.x, lower.x > 0.0);
    return vec2<f32>(0.0, min(exit, farthest));
}

fn cloud_altitude(position: vec3<f32>) -> f32 {
    let horizontal = position.xz - frame.camera_position.xz;
    return position.y + dot(horizontal, horizontal) / (2.0 * CLOUD_PLANET);
}

// The two channels of the original Eclipse noise tile hold adjacent slices
// (G is R offset by 193 rows). Hardware filtering provides both horizontal
// axes, leaving just one lerp in the vertical direction.
fn cloud_noise_volume(world: vec3<f32>, scale: f32) -> f32 {
    let pos = world * vec3<f32>(0.5, 1.0, 0.5) * scale;
    let uv = (pos.xz + vec2<f32>(0.0, floor(pos.y) * 193.0)) / 512.0;
    let slices = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv, 0.0).gr;
    return mix(slices.x, slices.y, fract(pos.y));
}

fn cloud_fifth(x: f32) -> f32 {
    let squared = x * x;
    return squared * squared * x;
}

fn cloud_storm_shape(position: vec3<f32>, h: f32, wind: f32) -> f32 {
    // Eclipse's distant storm towers and their lower bank. As in the Iris
    // shader, the storm deck starts beyond the near cumulus layers.
    let distance = length(position - frame.camera_position);
    if distance <= 5000.0 {
        return 0.0;
    }
    let pos = position.xz * 0.25;
    let center = (pos - wind * 10.0) / 2700.0;
    let cell = max(sin(center.x) * cos(center.y), 0.0);
    let tower = mix(saturate(2.0 * cell - 0.5), saturate(4.0 * cell), frame.thunder)
        * smoothstep(5000.0, 10000.0, distance);
    let base = 1.0 - cloud_fifth(1.0 - saturate(h * 800.0));
    let cap = min(exp(-h), 1.0 - cloud_fifth(h));
    let crown = min(exp(-0.1 * h), 1.0 - cloud_fifth(h) * h * h);
    let body = max(0.0, tower - 1.0 + (cap + 1.0 - crown) * base);
    var shape = pow(body, 1.0 + smoothstep(0.4, 0.8, h));
    if h < 0.45 {
        let lower_noise = textureSampleLevel(cloud_noise, cloud_noise_sampler, (pos - wind * 4.0) / 9000.0, 0.0).r;
        let coverage = (0.1 + lower_noise * (1.0 - smoothstep(0.2, 0.45, h))) * inverseSqrt(1.1);
        let relative = h / 0.45;
        let lower_top = 1.0 - cloud_fifth(relative) * pow(relative, 4.0);
        shape += max(0.0, coverage * smoothstep(5000.0, 7000.0, distance) + base * lower_top - 1.0);
    }
    return saturate(shape);
}

// A negative footprint selects Eclipse's shadow LOD. The full path uses
// the 600/250 detail frequencies of the two cumulus layers. R and G have
// mean 0.236 and a correlation length of about 17 texels in noises.png.
fn cloud_density(
    position: vec3<f32>, bounds: vec2<f32>, kind: u32, footprint: f32,
) -> f32 {
    let height = cloud_altitude(position);
    let thickness = bounds.y - bounds.x;
    let bottom_height = height - bounds.x;
    let h = bottom_height / thickness;
    if h <= 0.0 || h >= 1.0 {
        return 0.0;
    }

    let wind = eclipse_cloud_wind();
    let large = kind == 1u;
    let storm = kind == 2u;
    var shape = 0.0;
    if storm {
        shape = cloud_storm_shape(position, h, wind);
    } else {
        let coverage = eclipse_cumulus_shape(position.xz, large);
        let bottom = 1.0 - cloud_fifth(1.0 - saturate(bottom_height / 25.0));
        let top = min(exp(-0.5 * h), 1.0 - cloud_fifth(h));
        shape = max(0.0, min(coverage, saturate(bounds.y - height)) + bottom * top - 1.0);
    }
    if shape <= 0.001 {
        return 0.0;
    }

    let mass = select(select(0.5, 0.6, large) + (frame.rain + frame.thunder) * 0.1,
        0.8 * smoothstep(0.08, 0.52, frame.thunder), storm);
    if footprint < 0.0 {
        return max(0.0, shape - 0.135) * mass;
    }

    let slope = max(bottom_height - 20.0, 0.0) / (thickness * 0.20);
    let shear = slope * sqrt(slope) - wind * 0.25;
    let warped = vec3<f32>(position.x * 0.25 + shear, height * select(0.005, 1.0/192.0, storm),
        position.z * 0.25 + shear);
    let broad_frequency = select(select(200.0, 70.0, large), 9.5, storm) / 18.0;
    let fine_frequency = select(select(600.0, 250.0, large), 29.0, storm) / 18.0;
    let texels = footprint * 0.125;
    let falloff = select(h, 1.0 - saturate((bounds.y - height) / 4600.0), storm);
    let edge = 1.0 - shape;
    var broad = 0.236019;
    if texels * broad_frequency < 20.0 {
        let sample_broad = cloud_noise_volume(warped, broad_frequency);
        broad = mix(sample_broad, broad, smoothstep(5.0, 20.0, texels * broad_frequency));
    }
    // Approximate the mean absolute deviation of unresolved small billows.
    // Using |mean - height| alone would remove them at mid altitude.
    let delta = 0.236019 - falloff;
    var fine = sqrt(delta * delta + 0.009);
    if texels * fine_frequency < 17.0 {
        let sample_fine = abs(cloud_noise_volume(warped, fine_frequency) - falloff);
        fine = mix(sample_fine, fine, smoothstep(3.5, 17.0, texels * fine_frequency));
    }
    let amplitude = select(0.75 * edge * edge, 0.65 * edge, storm);
    var erosion = (1.0 - broad) * sqrt(edge)
        + fine * amplitude * (1.0 - falloff * select(0.25, 0.5, kind != 0u));
    erosion *= erosion;
    let erosion_scale = select(1.0, 1.0 - smoothstep(0.5, 1.01, h), storm);
    return max(0.0, shape - 0.5 * erosion * erosion * erosion_scale) * mass;
}

fn cloud_light_depth(
    position: vec3<f32>, bounds: vec2<f32>, kind: u32, light: vec3<f32>, shift: f32,
) -> vec2<f32> {
    let storm = kind == 2u;
    let count = select(select(2u, 3u, cloud_quality > 0u), select(4u, 7u, cloud_quality == 2u), storm);
    var stride = select(20.0, 80.0, storm);
    var shadow = 0.0;
    for (var i = 0u; i < count; i++) {
        let offset = (select(0.25, 0.5, storm) + f32(i) + shift) * stride;
        shadow += cloud_density(position + light * offset, bounds, kind, -1.0);
        if storm {
            stride *= 1.374;
        }
    }
    var skylight = 1.0;
    if cloud_quality > 0u {
        let plane_ray = light.xz / max(abs(light.y), 0.025);
        if kind == 0u {
            let above = vec3<f32>(position.x, 420.0, position.z);
            let overhead = cloud_density(above, vec2<f32>(400.0, 800.0), 1u, -1.0);
            let large_density = 0.6 + 0.1 * (frame.rain + frame.thunder);
            skylight = mix(0.2 * large_density, 1.0, cloud_fifth(1.0 - overhead));
            let projected = plane_ray * max(420.0 - position.y, 0.0);
            let higher = above + vec3<f32>(projected.x, 0.0, projected.y);
            shadow += 3.0 * cloud_density(higher, ECLIPSE_CLOUD_LARGE, 1u, -1.0);
        }
        let high = position.xz + plane_ray * max(CLOUD_ALTOSTRATUS - position.y, 0.0);
        shadow += eclipse_altostratus_shape(high) * 0.10 * (1.0 - abs(light.y));
    }
    return vec2<f32>(shadow, skylight);
}

// HG-Draine scaled by 4π, so one is isotropic. Interpolating over
// four lobes approximates broad multiple scattering in the dense cores.
fn cloud_phase(cosine: f32, g: f32) -> f32 {
    let draine = (1.0 + 0.9 * cosine * cosine) / (1.0 + 0.3 * (1.0 + 2.0 * g * g));
    return eclipse_phase(cosine, g) * draine;
}

fn cloud_phase_levels(cosine: f32) -> vec4<f32> {
    return vec4<f32>(cloud_phase(cosine, 0.80), cloud_phase(cosine, 0.55),
        cloud_phase(cosine, 0.35), cloud_phase(cosine, 0.10));
}

fn cloud_forward(lobes: vec4<f32>, powder: f32) -> f32 {
    return mix(mix(lobes.x, lobes.y, powder), mix(lobes.z, lobes.w, powder), powder);
}

fn cloud_ambient(ray: vec3<f32>, orbit: EclipseOrbit, aurora: f32) -> CloudLighting {
    let sun = eclipse_sun_direction();
    let sun_cos = clamp(dot(ray, sun), -1.0, 1.0);
    let moon_cos = clamp(dot(ray, orbit.moon), -1.0, 1.0);
    let sun_up = smoothstep(-0.06, 0.10, sun.y);
    let day = sun_up * sun_up * solar_visibility(orbit);
    // The light table contains Eclipse's sunColorSSBO / 2400 and
    // skyGroundColSSBO / 1200. The phase function supplies the forward peak.
    let sunlight = textureLoad(lightning_state, vec2<i32>(2, 0), 0).rgb * day;
    let lunar_altitude = smoothstep(0.0, 0.20, orbit.moon.y);
    let moonlight = CLOUD_MOON_TINT * 0.009375 * saturate(10.0 * orbit.moon.y + 0.5)
        * lunar_altitude * lunar_altitude
        * eclipse_moon_phase(orbit) * (1.0 - sun_up * sun_up);
    let ground = textureLoad(lightning_state, vec2<i32>(3, 0), 0).rgb;
    let ambient = ground * (1.0 + sun_up);
    let light_dir = unit(mix(orbit.moon, sun, smoothstep(-0.06, 0.06, sun.y)));
    let flashed = textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5;
    let flash = select(0.0, mix(0.62, 0.31, sun_up), flashed);
    var horizon = ground;
    if frame.camera_position.y > ECLIPSE_CLOUD_SMALL.x {
        let above = saturate((frame.camera_position.y - ECLIPSE_CLOUD_SMALL.x) / 100.0);
        horizon = mix(ground, eclipse_atmosphere(ray, orbit), above);
    }
    let phase_sun = cloud_phase_levels(sun_cos);
    let phase_moon = cloud_phase_levels(moon_cos);
    let backscatter = 2.0 * vec2<f32>(cloud_phase(-sun_cos, 0.25), cloud_phase(-moon_cos, 0.25));
    // The scattered light uses the same spectral phase as the low curtain.
    let nightglow = vec3<f32>(0.62931, 0.56482, 0.98330) * (0.015 * aurora);
    return CloudLighting(sunlight, moonlight, light_dir, ambient, horizon, phase_sun, phase_moon, backscatter, flash, nightglow);
}

fn cloud_terrain_visibility(position: vec3<f32>, distance: f32) -> f32 {
    if frame.has_shadow == 0u || distance > frame.shadow_distance * 1.4 {
        return 1.0;
    }
    let p = shadow_position(position - frame.camera_position);
    let edge = max(max(abs(p.x - 0.5), abs(p.y - 0.5)), abs(p.z - 0.5));
    if edge >= 0.497 {
        return 1.0;
    }
    let visibility = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z);
    let fade = smoothstep(1.1, 1.4, distance / max(1.0, frame.shadow_distance));
    return mix(visibility, 1.0, max(fade, smoothstep(0.44, 0.497, edge)));
}

fn cloud_march(
    ray: vec3<f32>, range: vec2<f32>, bounds: vec2<f32>, kind: u32, jitter: f32,
    light: CloudLighting, pixel_angle: f32,
) -> CloudTrace {
    if range.y <= range.x {
        return CloudTrace(vec4<f32>(0.0), vec2<f32>(0.0), vec4<f32>(0.0));
    }
    let low_count = select(8u, 7u, kind != 0u);
    let normal_count = select(12u, 10u, kind != 0u);
    let high_count = select(18u, 15u, kind != 0u);
    let count = select(select(low_count, normal_count, cloud_quality > 0u), high_count, cloud_quality == 2u);
    let samples = select(count, count * 2u, kind == 2u);
    let span = range.y - range.x;
    let skew = smoothstep(600.0, 4800.0, span) * 0.65;
    let sample_width = 1.0 / f32(samples);
    // Most light comes from the first quarter of the bank. Evaluate the
    // altitude correction there once instead of two RGB powers per step.
    let height_scale = vec3<f32>(1.0 - 0.5 * mix(bounds.x, bounds.y, 0.25) / 7000.0);
    let direct_sun = pow(light.sun, height_scale);
    let direct_moon = pow(light.moon, height_scale);
    var transmittance = 1.0;
    var color = vec3<f32>(0.0);
    var first_hit = 0.0;
    var last_hit = 0.0;
    for (var i = 0u; i < samples; i += 1u) {
        let t = f32(i) * sample_width;
        let next_t = t + sample_width;
        let segment_start = range.x + mix(t, t * t, skew) * span;
        let segment_end = range.x + mix(next_t, next_t * next_t, skew) * span;
        let step_size = segment_end - segment_start;
        let distance = mix(segment_start, segment_end, jitter);
        let position = frame.camera_position + ray * distance;
        let height = saturate((cloud_altitude(position) - bounds.x) / (bounds.y - bounds.x));
        let body = cloud_density(position, bounds, kind, distance * pixel_angle);
        let base_fade = saturate(height * 4.0);
        let density = body * base_fade * base_fade;
        if density < 0.00004 {
            continue;
        }
        let alpha = 1.0 - exp(-density * min(step_size, select(230.0, 520.0, kind == 2u)));
        if alpha > 0.006 {
            if first_hit == 0.0 {
                first_hit = max(0.02, segment_start);
            }
            last_hit = segment_end;
        }
        let lighting = cloud_light_depth(position, bounds, kind, light.light_dir, 1.0 - jitter);
        // The 4π phase normalization cancels Iris's 2π Beer coefficient.
        let beer = 0.5 * exp(-5.0 * lighting.x);
        let powder = min(exp(-4.0 * exp(-4.0 * density)) * 3.5, 1.0);
        let terrain = cloud_terrain_visibility(position, distance);
        let indirect_shadow = 1.0 - height;
        let ambient = light.ambient * lighting.y
            * mix(1.0, exp2(-5.0 * body), indirect_shadow * indirect_shadow);
        let sun = direct_sun * (cloud_forward(light.sun_phase, powder) + powder * light.backscatter.x);
        let moon = direct_moon * (cloud_forward(light.moon_phase, powder) + powder * light.backscatter.y);
        var radiance = ambient + (sun + moon) * (beer * terrain);
        radiance += light.aurora * (height * lighting.y * lighting.y);
        // The client exposes a real sky flash, but no bolt position. Scatter
        // its ambient flash through the cloud without inventing a source point.
        radiance += vec3<f32>(0.59, 0.76, 1.0) * light.flash * (0.33 + 0.67 * powder);
        let horizontal = distance * length(ray.xz) / (1.0 + max(position.y - frame.camera_position.y, 0.0) * 0.0025);
        let haze = exp2(-min(0.0006, 1.66 / max(frame.far, 1.0)) * horizontal);
        color += mix(light.horizon, radiance, haze) * alpha * transmittance;
        transmittance *= 1.0 - alpha;
        if transmittance < 0.006 {
            // Finish an opaque column before the HDR solar disc is composited.
            // A small residual transparency is otherwise visible as a white spot.
            color /= 1.0 - transmittance;
            transmittance = 0.0;
            break;
        }
    }
    let distance_fade = 1.0 - smoothstep(select(5600.0, 18700.0, kind == 2u),
        select(13900.0, 45700.0, kind == 2u), range.x);
    let premultiplied = vec4<f32>(color, 1.0 - transmittance) * distance_fade;
    return CloudTrace(premultiplied, vec2<f32>(first_hit, last_hit), premultiplied);
}

fn cloud_gradient(cell: vec2<f32>) -> vec2<f32> {
    var p = fract(cell.xyx * vec3<f32>(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yzx + 33.33);
    let g = fract((p.xx + p.yz) * p.zy) - 0.5;
    return g * inverseSqrt(max(dot(g, g), 1e-8));
}

// Curl of the interpolated Perlin gradients. The three frequencies and
// amplitudes match the high cirrus deck in Eclipse's volumetricClouds.glsl.
fn cloud_curl(coord: vec2<f32>) -> vec2<f32> {
    let cell = floor(coord);
    let f = fract(coord);
    let u = f * f * (3.0 - 2.0 * f);
    let k = f * (1.0 - f);
    let derivative = 30.0 * k * k;
    let x = vec2<f32>(1.0, 0.0);
    let z = vec2<f32>(0.0, 1.0);
    let a = dot(cloud_gradient(cell), f);
    let b = dot(cloud_gradient(cell + x), f - x);
    let c = dot(cloud_gradient(cell + z), f - z);
    let d = dot(cloud_gradient(cell + 1.0), f - 1.0);
    return vec2<f32>(mix(c - a, d - b, u.x) * derivative.y,
        -mix(b - a, d - c, u.y) * derivative.x);
}

fn cloud_cirrus_shape(plane: vec2<f32>) -> f32 {
    let wind = eclipse_cloud_wind();
    let coord = plane.yx + 6.0 * wind;
    let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler, (plane + 2.0 * wind) / 80000.0, 0.0).b;
    let veil = textureSampleLevel(cloud_noise, cloud_noise_sampler, coord * 0.000005, 0.0).r;
    // Even the three brightest strands cannot fill this part of the veil.
    let holes = broad * 0.40 + veil;
    if holes > 0.41 {
        return 0.0;
    }
    var curl = cloud_curl(coord * 0.00002) * 0.5;
    if cloud_quality > 0u {
        curl += cloud_curl(coord * 0.00005) * 0.25;
        curl += cloud_curl(coord * 0.00018) * 0.125;
    }
    var strands = 0.30 * textureSampleLevel(cloud_noise, cloud_noise_sampler,
        coord * 0.00002 + curl * 1.3, 0.0).r;
    strands += 0.15 * textureSampleLevel(cloud_noise, cloud_noise_sampler,
        coord * 0.00008 + curl * 3.51, 0.0).r;
    strands += 0.075 * textureSampleLevel(cloud_noise, cloud_noise_sampler,
        coord * 0.00032 + curl * 9.477, 0.0).r;
    return saturate((0.07 - holes + strands) * inverseSqrt(0.07));
}

fn cloud_high(ray: vec3<f32>, altitude: f32, cirrus: bool, light: CloudLighting) -> vec4<f32> {
    let camera_below = frame.camera_position.y <= altitude;
    let roots = cloud_layer_roots(frame.camera_position.y, ray.y, altitude);
    let distance = select(roots.x, roots.y, camera_below);
    let ground = cloud_layer_roots(frame.camera_position.y, ray.y, 0.0).x;
    if distance <= 0.0 || distance >= 150000.0 || (ground > 1.0 && distance >= ground) {
        return vec4<f32>(0.0);
    }
    let plane = frame.camera_position.xz + ray.xz * distance;
    var shape: f32;
    if cirrus {
        shape = cloud_cirrus_shape(plane);
    } else {
        shape = eclipse_altostratus_shape(plane);
    }
    let density = select(0.10, 0.005, cirrus) * (1.0 - smoothstep(75000.0, 150000.0, distance));
    let body = shape * density;
    if body < 1e-5 {
        return vec4<f32>(0.0);
    }
    let length_in_layer = 5.0 * inverseSqrt(ray.y * ray.y + dot(ray.xz, ray.xz) / 65025.0);
    let opacity = 1.0 - exp(-length_in_layer * body);
    var depth = 2.0 * body;
    if !cirrus && cloud_quality > 0u {
        depth = (eclipse_altostratus_shape(plane + light.light_dir.xz * 50.0)
            + eclipse_altostratus_shape(plane + light.light_dir.xz * 150.0)) * density;
    }
    let beer = 0.5 * exp(-5.0 * depth * (1.0 - abs(light.light_dir.y)));
    let powder = min(exp(-4.0 * exp(-4.0 * body)) * 3.5, 1.0);
    let altitude_scale = vec3<f32>(1.0 - 0.5 * altitude / 7000.0);
    let sun = pow(light.sun, altitude_scale) * (cloud_forward(light.sun_phase, powder) + powder * light.backscatter.x);
    let moon = pow(light.moon, altitude_scale) * (cloud_forward(light.moon_phase, powder) + powder * light.backscatter.y);
    let ambient = light.ambient * mix(1.0, exp2(-5.0 * body), 0.25);
    let radiance = ambient + (sun + moon) * beer + vec3<f32>(0.46, 0.62, 0.90) * light.flash + light.aurora;
    let horizontal = distance * length(ray.xz) / (1.0 + max(altitude - frame.camera_position.y, 0.0) * 0.0025);
    let haze = exp2(-0.4 * min(0.0006, 1.66 / max(frame.far, 1.0)) * horizontal);
    return vec4<f32>(mix(light.horizon, radiance, haze) * opacity, opacity);
}

fn cloud_over(front: vec4<f32>, back: vec4<f32>) -> vec4<f32> {
    return front + back * (1.0 - front.a);
}

fn cloud_combine(front: CloudTrace, back: CloudTrace) -> CloudTrace {
    let close = front.foreground.a > 0.006 && front.depth.x > 0.0;
    return CloudTrace(cloud_over(front.color, back.color), select(back.depth, front.depth, close),
        select(back.foreground, front.foreground, close));
}

fn cloud_along(
    view_ray: vec3<f32>, ray: vec3<f32>, jitter: f32, orbit: EclipseOrbit, aurora: f32, probe: bool,
) -> CloudTrace {
    // The horizon bend affects intersections only. Scattering stays aligned
    // to the actual sun, moon and lens flare in screen space.
    let light = cloud_ambient(view_ray, orbit, aurora);
    let ray_scale = abs(dot(ray, frame.view_inverse[2].xyz));
    let camera_angle = 2.0 * ray_scale / max(1.0, cloud_grid_size().y * abs(frame.projection[1].y));
    // Keep the probe independent of camera yaw and field of view.
    let pixel_angle = select(camera_angle, (1.41421356 * PI) / f32(cloud_probe_width()), probe);
    let small_range = cloud_layer_range(ray, ECLIPSE_CLOUD_SMALL, 14200.0);
    let large_range = cloud_layer_range(ray, ECLIPSE_CLOUD_LARGE, 16000.0);
    let small_front = small_range.x <= large_range.x;
    let first = select(1u, 0u, small_front);
    let front_bounds = select(ECLIPSE_CLOUD_LARGE, ECLIPSE_CLOUD_SMALL, small_front);
    let front_range = select(large_range, small_range, small_front);
    var lower = cloud_march(ray, front_range, front_bounds, first, jitter, light, pixel_angle);
    if lower.color.a < 0.994 {
        let back_bounds = select(ECLIPSE_CLOUD_SMALL, ECLIPSE_CLOUD_LARGE, small_front);
        let back_range = select(small_range, large_range, small_front);
        let back = cloud_march(ray, back_range, back_bounds, 1u - first, 1.0 - jitter, light, pixel_angle);
        lower = cloud_combine(lower, back);
    }
    if frame.thunder > 0.08 && (lower.color.a < 0.994 || frame.camera_position.y >= CLOUD_STORM.x) {
        let storm_range = cloud_layer_range(ray, CLOUD_STORM, 46400.0);
        let storm = cloud_march(ray, storm_range, CLOUD_STORM, 2u, fract(jitter + 0.732051), light, pixel_angle);
        if frame.camera_position.y >= CLOUD_STORM.x {
            lower = cloud_combine(storm, lower);
        } else {
            lower = cloud_combine(lower, storm);
        }
    }
    if lower.color.a < 0.994 {
        var high = cloud_high(ray, CLOUD_ALTOSTRATUS, false, light);
        high = cloud_over(high, cloud_high(ray, CLOUD_CIRRUS, true, light));
        lower.color = cloud_over(lower.color, high);
    }
    return lower;
}

// Pre-integrate the Eclipse colour curve over nine altitude intervals.
// Each entry is (red, green, blue, height). The lower violet edge fades
// into the green upper curtain. Work is restricted to clear, polar nights.
const AURORA_BANDS = array<vec4<f32>, 9>(
    vec4<f32>(0.206183, 0.085646, 0.246283, 0.808337),
    vec4<f32>(0.078190, 0.073298, 0.124084, 0.842807),
    vec4<f32>(0.043649, 0.076612, 0.090722, 0.880629),
    vec4<f32>(0.025073, 0.104846, 0.081647, 0.935413),
    vec4<f32>(0.003323, 0.055685, 0.026941, 0.999593),
    vec4<f32>(0.000215, 0.041532, 0.012734, 1.054786),
    vec4<f32>(0.001508, 0.036639, 0.005184, 1.126513),
    vec4<f32>(0.002594, 0.010571, 0.000222, 1.207241),
    vec4<f32>(0.002098, 0.003285, 0.000046, 1.270932)
);

fn aurora_curtains(ray: vec3<f32>) -> vec3<f32> {
    let projected = ray.zx / (0.4 + 2.0 * ray.y);
    let clock = frame.time * (TAU / 3600.0);
    let drift = vec2<f32>(sin(32.0 * clock), cos(39.0 * clock)) * 0.043;
    var glow = vec3<f32>(0.0);
    for (var i = 0u; i < 9u; i++) {
        let band = AURORA_BANDS[i];
        let plane = projected * band.w;
        let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler, plane * 0.095 + drift, 0.0);
        let warp = (broad.rg - 0.236) * 0.115;
        let fine = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            plane * vec2<f32>(0.75, 0.31) + warp - drift, 0.0);
        let along = dot(plane, vec2<f32>(1.12, -1.36)) + 0.87 * broad.b + 0.19 * fine.r;
        let fold = abs(fract(along) - 0.5);
        let emission = 0.012 + (0.088 + 0.73 * fine.g) * exp2(-22.0 * fold);
        glow += band.rgb * emission;
    }
    let height = saturate(ray.y + 0.025);
    let extinction = 1.0 - exp2(-50.0 * height * height);
    return pow(glow, vec3<f32>(1.45)) * (1.26875 * extinction);
}

// One half float exactly stores 2039 successive world ticks. Using a prime
// period also catches common clock jumps such as /time set noon at midnight.
// A sign change tags the start and end of a lightning flash.
fn cloud_history_stamp() -> f32 {
    let tick = round(eclipse_cloud_wind() * 20.0) % 2039.0;
    let flash = textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5;
    return (tick + 1.0) * select(1.0, -1.0, flash);
}

fn cloud_reproject(
    current: CloudTrace, uv: vec2<f32>, view_ray: vec3<f32>, cloud_ray: vec3<f32>, stamp: f32,
) -> CloudTrace {
    if frame.reset_reasons != 0u || frame.delta_time <= 0.0 || frame.delta_time > 0.12
        || dot(frame.camera_motion, frame.camera_motion) > 64.0 {
        return current;
    }
    let prior_stamp = textureLoad(cloud_layers_previous, vec2<i32>(0), 0).w;
    let delta = abs(stamp) - abs(prior_stamp);
    let wind = (delta - 2039.0 * round(delta / 2039.0)) * 0.05;
    if prior_stamp * stamp <= 0.0 || abs(wind) > 0.25 {
        return current;
    }

    // The two shape-defining texture coordinates move by four and twelve
    // world units per unit of wind. With a frozen game clock both stay still.
    let hit = current.depth.x > 0.0;
    let depth = select(6000.0, mix(current.depth.x, current.depth.y, 0.30), hit);
    let altitude = frame.camera_position.y + cloud_ray.y * depth;
    let speed = select(0.0, select(4.0, 12.0, altitude > 390.0), hit && altitude < 690.0);
    let previous_position = view_ray * depth + frame.camera_motion - vec3<f32>(speed * wind, 0.0, speed * wind);
    let clip = frame.previous_view_projection * vec4<f32>(previous_position, 1.0);
    if clip.w <= 0.001 {
        return current;
    }
    let previous_uv = clip.xy / clip.w * vec2<f32>(0.5, -0.5) + 0.5;
    if any(previous_uv <= vec2<f32>(0.0)) || any(previous_uv >= vec2<f32>(1.0)) {
        return current;
    }
    let target_uv = cloud_texture_uv(previous_uv);
    let atlas_uv = target_uv * (CLOUD_TEXTURE_SIZE / CLOUD_ATLAS_SIZE);
    let last = textureSampleLevel(cloud_view_previous, linear_sampler, atlas_uv, 0.0);
    let last_extent = textureSampleLevel(cloud_layers_previous, linear_sampler, cloud_layer_uv(target_uv, false), 0.0);
    let last_depth = mix(last_extent.x, last_extent.y, 0.30) / max(last_extent.z, 0.001);
    let depth_error = abs(last_depth - length(previous_position)) / max(12.0, depth);
    let opacity_error = abs(last.a - current.color.a);
    let old_light = dot(last.rgb, LUMA);
    let new_light = dot(current.color.rgb, LUMA);
    let light_error = abs(old_light - new_light) / (0.08 + old_light + new_light);
    let movement = length((uv - previous_uv) * cloud_grid_size());
    // At a stationary edge the difference between a clear and an opaque
    // sample comes from the stochastic march itself. Discarding that history
    // leaves isolated dots exactly where temporal averaging matters most.
    let motion = smoothstep(0.05, 1.75, movement + 3.0 * abs(wind));
    var rejection = max(smoothstep(0.24, 0.90, opacity_error),
        smoothstep(0.48, 0.95, light_error));
    if hit && last_extent.z > 0.04 {
        rejection = max(rejection, smoothstep(0.25, 0.85, depth_error));
    }
    let history = min(0.942, exp(-5.0 * frame.delta_time));
    let confidence = (1.0 - rejection * motion) * (1.0 - 0.43 * smoothstep(0.7, 12.0, movement));
    let weight = history * confidence;
    var resolved = current;
    resolved.color = mix(current.color, last, weight);

    // The foreground is also used for terrain intersections. Filter only
    // when it represents the same visible layer in both frames.
    if hit && last_extent.z > 0.04 && abs(last.a - last_extent.z) < 0.025
        && abs(current.foreground.a - current.color.a) < 0.025 {
        resolved.depth = mix(current.depth, last_extent.xy / last_extent.z, weight * 0.5);
        resolved.foreground = mix(current.foreground, last, weight);
    }
    return resolved;
}

fn store_cloud_probe(
    cell: vec2<i32>, ray: vec3<f32>, cloud: CloudTrace, orbit: EclipseOrbit, stamp: f32, jitter: f32,
) {
    // prepare4 traces the sky once in world directions, then includes the
    // entire illuminated air column even beyond the camera's field of view.
    var light = eclipse_atmosphere(ray, orbit) * (1.0 - cloud.color.a) + cloud.color.rgb;
    if shafts_strength > 0.0 {
        var limit = clamp(frame.render_distance, 16.0, 1024.0);
        if cloud.depth.x > 0.0 {
            limit = mix(limit, min(limit, cloud.depth.x), cloud.foreground.a);
        }
        let fog = overworld_volume(vec3<f32>(0.0), ray, limit, jitter, orbit, 0.0, 0.0, 0.0, true);
        light = light * fog.a + fog.rgb;
    }
    // A stationary reflection can accumulate across camera rotations. Drop
    // the history after a time jump, a teleport or a lightning transition.
    if frame.reset_reasons == 0u && frame.delta_time > 0.0 && frame.delta_time < 0.13 {
        let previous = textureLoad(cloud_view_previous, cell, 0);
        let delta = abs(stamp) - abs(previous.a);
        let ticks = abs(delta - 2039.0 * round(delta / 2039.0));
        let movement = length(frame.camera_motion);
        if stamp * previous.a > 0.0 && ticks <= 5.0 && movement < 8.0 {
            let weight = min(0.94, exp(-4.0 * frame.delta_time - 0.32 * movement));
            light = mix(light, previous.rgb, weight);
        }
    }
    textureStore(cloud_view, cell, vec4<f32>(clamp(light, vec3<f32>(0.0), vec3<f32>(65000.0)), stamp));
}

fn compute(input: ComputeInput) {
    if !input.in_bounds || frame.dimension != 0 {
        return;
    }
    let size = cloud_grid_size();
    let cell = vec2<i32>(input.cell.xy);
    let uv = (vec2<f32>(cell) + 0.5) / size;
    let probe = cell.y >= 544;
    var noise_key = cell;
    var ray: vec3<f32>;
    if probe {
        let width = i32(cloud_probe_width());
        let strip = cell.x / 257;
        let pixel = vec2<i32>(cell.x % 257, cell.y - 544 + strip * 43);
        if strip > 2 || pixel.x > width || pixel.y > width / 2 {
            return;
        }
        // At the seam, the poles and the strip joins, generate the exact
        // same ray and noise sequence from either copy of the texel.
        let pole = pixel.y == width / 2;
        noise_key = vec2<i32>(select(pixel.x % width, 0, pole), pixel.y);
        let longitude = (f32(noise_key.x) / f32(width) - 0.5) * TAU;
        let pitch = f32(noise_key.y) * PI / f32(width);
        let horizontal = vec2<f32>(-sin(longitude), -cos(longitude)) * cos(pitch);
        ray = select(vec3<f32>(horizontal.x, sin(pitch), horizontal.y), UP, pole);
    } else {
        if any(input.cell.xy >= vec2<u32>(size)) {
            return;
        }
        let ndc = (uv - 0.5) * vec2<f32>(2.0, -2.0);
        let near = frame.projection_inverse * vec4<f32>(ndc, 0.5, 1.0);
        let far = frame.projection_inverse * vec4<f32>(ndc, 0.008, 1.0);
        ray = unit((frame.view_inverse * vec4<f32>(far.xyz / far.w - near.xyz / near.w, 0.0)).xyz);
    }
    let orbit = eclipse_orbit(eclipse_mode);
    let aurora = eclipse_aurora_amount(orbit);
    if !probe && !clouds_on && aurora <= 0.0 {
        return;
    }
    let stamp = cloud_history_stamp();
    var cloud = CloudTrace(vec4<f32>(0.0), vec2<f32>(0.0), vec4<f32>(0.0));
    var jitter = 0.5;
    if ray.y >= -0.0301 || frame.camera_position.y >= ECLIPSE_CLOUD_SMALL.x {
        let lift = 0.03 * (1.0 - saturate((frame.camera_position.y - ECLIPSE_CLOUD_SMALL.x) / 100.0));
        let cloud_ray = unit(ray + vec3<f32>(0.0, lift, 0.0));
        if clouds_on || probe {
            let noise_cell = noise_key % vec2<i32>(textureDimensions(cloud_noise));
            let blue = textureLoad(cloud_noise, noise_cell, 0).a;
            let seed = fract(blue + f32(frame.frame_index % 256u) * 0.61803399);
            jitter = select(0.07 + seed * 0.86, 0.36 + 0.28 * blue, frame.delta_time <= 0.0);
        }
        if clouds_on {
            cloud = cloud_along(ray, cloud_ray, jitter, orbit, aurora, probe);
        }
        if aurora > 0.0 && ray.y > -0.025 && cloud.color.a < 0.999 {
            let glow = aurora_curtains(ray) * (aurora * (1.0 - cloud.color.a));
            cloud.color += vec4<f32>(glow, 0.0);
        }
        if clouds_on && !probe {
            cloud = cloud_reproject(cloud, uv, ray, cloud_ray, stamp);
        }
    }
    if probe {
        store_cloud_probe(cell, ray, cloud, orbit, stamp, jitter);
        return;
    }
    textureStore(cloud_view, cell, cloud.color);
    let depth_weight = select(0.0, cloud.foreground.a, cloud.depth.x > 0.0);
    let foreground_cell = cell + vec2<i32>(i32(CLOUD_TEXTURE_SIZE.x), 0);
    textureStore(cloud_layers, cell, vec4<f32>(cloud.depth * depth_weight, depth_weight, stamp));
    textureStore(cloud_layers, foreground_cell, select(vec4<f32>(0.0), cloud.foreground, depth_weight > 0.0));
}
