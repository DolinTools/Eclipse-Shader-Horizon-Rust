const CLOUD_PLANET = ECLIPSE_PLANET_RADIUS * 1000.0;
const CLOUD_STORM = vec2<f32>(690.0, 4580.0);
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

fn cloud_noise_volume(world: vec3<f32>, scale: f32) -> f32 {
    let pos = world * vec3<f32>(0.5, 1.0, 0.5) * scale;
    let base = floor(pos);
    let fraction = pos - base;
    let blend = fraction * fraction * (3.0 - 2.0 * fraction);
    // The red and green slices in the original Eclipse noise tile are
    // offset by 193 texels, so one fetch interpolates the third axis.
    let uv = (base.xz + blend.xz + vec2<f32>(0.0, base.y * 193.0)) / 512.0;
    let slices = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv, 0.0).gr;
    return mix(slices.x, slices.y, blend.y);
}

fn cloud_density(
    position: vec3<f32>, bounds: vec2<f32>, kind: u32, footprint: f32,
) -> f32 {
    let height = cloud_altitude(position);
    let h = (height - bounds.x) / (bounds.y - bounds.x);
    if h <= 0.0 || h >= 1.0 {
        return 0.0;
    }

    let wind = eclipse_cloud_wind();
    let large = kind != 0u;
    let thickness = bounds.y - bounds.x;
    let bottom_height = height - bounds.x;
    let top_height = bounds.y - height;
    var shape = 0.0;
    if kind == 2u {
        let anvil = smoothstep(0.45, 0.78, h);
        let leeward = position.xz - h * h * 100.0 * vec2<f32>(0.94, 0.36);
        let tower_uv = (leeward + wind * 4.1) / 57600.0;
        let tower = textureSampleLevel(cloud_noise, cloud_noise_sampler, tower_uv, 0.0).b;
        let cap = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            tower_uv * vec2<f32>(0.84, 1.18) + vec2<f32>(0.08, -0.02) * anvil, 0.0).g;
        let broad = mix(tower, max(tower, cap), anvil * 0.63) + 0.20 * frame.thunder;
        let fine = textureSampleLevel(cloud_noise, cloud_noise_sampler, (leeward - wind * 1.2) / 9800.0, 0.0).r;
        let envelope = smoothstep(0.0, 0.1, h) * smoothstep(0.0, 0.39, 1.0 - h);
        shape = max(0.0, broad * 0.7 + fine * 0.3 - 0.58 - h * h * 0.12) * envelope;
    } else {
        let coverage = eclipse_cumulus_shape(position.xz, large);
        let bottom = 1.0 - pow(1.0 - saturate(bottom_height / 25.0), 5.0);
        let top = min(exp(-0.5 * h), 1.0 - pow(h, 5.0));
        shape = max(0.0, min(coverage, saturate(top_height)) + bottom * top - 1.0);
    }
    if shape <= 0.001 {
        return 0.0;
    }

    var eroded = shape;
    if footprint < 12.0 {
        let shear = pow(max(bottom_height - 20.0, 0.0) / (thickness * 0.20), 1.5);
        let warped = position * vec3<f32>(0.25, 0.005, 0.25)
            + vec3<f32>(shear - wind * 0.25, 0.0, shear - wind * 0.25);
        let detail = select(600.0, 250.0, large) / 18.0;
        // Keep the larger billows visible, but average the smallest texture
        // cells as soon as their footprint falls below a cloud-buffer texel.
        let broad_sample = cloud_noise_volume(warped, detail * 0.075);
        let broad = mix(broad_sample, 0.50, smoothstep(5.0, 12.0, footprint));
        let fine = 1.0 - smoothstep(0.56, 2.20, footprint);
        var billows = broad;
        if fine > 0.0 {
            billows = mix(broad, cloud_noise_volume(warped, detail * 0.57), fine);
        }
        let edge = 1.0 - shape;
        var erosion = (1.0 - broad) * sqrt(edge)
            + abs(billows - h) * 0.75 * edge * edge * (1.0 - h * select(0.25, 0.5, large));
        erosion *= erosion;
        eroded -= mix(0.5 * erosion * erosion, 0.135, smoothstep(7.0, 12.0, footprint));
    } else {
        eroded -= 0.135;
    }
    let atmospheric_density = min(select(0.5, 0.6, large) + (frame.rain + frame.thunder) * 0.1, 1.0);
    let storm = smoothstep(0.08, 0.52, frame.thunder) * 1.68;
    return max(0.0, eroded) * select(atmospheric_density, storm, kind == 2u);
}

fn cloud_light_depth(position: vec3<f32>, bounds: vec2<f32>, kind: u32, light: vec3<f32>) -> f32 {
    let stride = select(20.0, 92.0, kind == 2u);
    let density_a = cloud_density(position + light * stride * 0.74, bounds, kind, 12.0);
    let density_b = cloud_density(position + light * stride * 1.74, bounds, kind, 12.0);
    var optical_depth = density_a + density_b;
    if cloud_quality > 0u {
        optical_depth += cloud_density(position + light * stride * 2.74, bounds, kind, 12.0);
        if kind == 0u && light.y > 0.12 {
            let higher = position + light * (max(428.0 - position.y, 0.0) / light.y);
            optical_depth += cloud_density(higher, ECLIPSE_CLOUD_LARGE, 1u, 12.0) * 1.8;
        }
    }
    return optical_depth;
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

fn cloud_ambient(ray: vec3<f32>, orbit: EclipseOrbit) -> CloudLighting {
    let sun = frame.sun_direction;
    let sun_cos = clamp(dot(ray, sun), -1.0, 1.0);
    let moon_cos = clamp(dot(ray, orbit.moon), -1.0, 1.0);
    let sun_up = smoothstep(-0.06, 0.10, sun.y);
    let day = sun_up * sun_up * solar_visibility(orbit);
    // The sun's broad lobe still colors the clouds, while the near-disk
    // lobe stays strong enough for the thin backlit silver rim.
    let direct_strength = mix(0.24, 1.27, smoothstep(0.955, 0.995, sun_cos));
    let sunlight = eclipse_direct_sun_tint(sun.y) * day * direct_strength;
    let lunar_altitude = smoothstep(0.0, 0.20, orbit.moon.y);
    let moonlight = vec3<f32>(0.064, 0.091, 0.145) * lunar_altitude * lunar_altitude
        * eclipse_moon_phase(orbit) * (1.0 - sun_up * sun_up);
    let ambient_day = sun_up * (1.0 - frame.thunder * 0.64) * (1.0 - orbit.dimming * 0.89);
    let ambient = vec3<f32>(0.010, 0.019, 0.038) + vec3<f32>(0.155, 0.192, 0.263) * ambient_day;
    let light_dir = unit(mix(orbit.moon, sun, smoothstep(-0.06, 0.06, sun.y)));
    let flashed = textureLoad(lightning_state, vec2<i32>(0), 0).a > 0.5;
    let flash = select(0.0, mix(0.62, 0.31, sun_up), flashed);
    let horizon = eclipse_atmosphere(ray, orbit);
    let phase_sun = cloud_phase_levels(sun_cos);
    let phase_moon = cloud_phase_levels(moon_cos);
    let backscatter = 2.0 * vec2<f32>(cloud_phase(-sun_cos, 0.25), cloud_phase(-moon_cos, 0.25));
    return CloudLighting(sunlight, moonlight, light_dir, ambient, horizon, phase_sun, phase_moon, backscatter, flash);
}

fn cloud_terrain_visibility(position: vec3<f32>, distance: f32) -> f32 {
    if frame.has_shadow == 0u || distance > frame.shadow_distance * 1.4 {
        return 1.0;
    }
    let p = shadow_position(position - frame.camera_position);
    if any(p <= vec3<f32>(0.003)) || any(p >= vec3<f32>(0.997)) {
        return 1.0;
    }
    return textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z);
}

fn cloud_march(
    ray: vec3<f32>, range: vec2<f32>, bounds: vec2<f32>, kind: u32, jitter: f32,
    light: CloudLighting,
) -> CloudTrace {
    if range.y <= range.x {
        return CloudTrace(vec4<f32>(0.0), vec2<f32>(0.0), vec4<f32>(0.0));
    }
    let low_count = select(8u, 7u, kind != 0u);
    let normal_count = select(14u, 11u, kind != 0u);
    let high_count = select(24u, 18u, kind != 0u);
    let samples = select(select(low_count, normal_count, cloud_quality > 0u), high_count, cloud_quality == 2u);
    let grid = cloud_grid_size();
    let pixel_angle = 2.0 / max(1.0, grid.y * abs(frame.projection[1].y));
    let span = range.y - range.x;
    let skew = smoothstep(600.0, 4800.0, span);
    let sample_width = 1.0 / f32(samples);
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
        let distance = mix(segment_start, segment_end, 0.21 + jitter * 0.58);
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
        let light_depth = cloud_light_depth(position, bounds, kind, light.light_dir);
        // Account for the short unmeasured path between this sample and
        // the first sun probe. An opaque core should not light like a rim.
        let near_shadow = body * 3.2;
        let beer = 0.5 * exp(-5.0 * (light_depth + near_shadow));
        let powder = min(exp(-4.0 * exp(-4.0 * density)) * 3.5, 1.0);
        let terrain = cloud_terrain_visibility(position, distance);
        let indirect_shadow = 1.0 - height;
        let ambient = light.ambient
            * mix(1.0, exp2(-5.0 * body), indirect_shadow * indirect_shadow)
            * mix(0.52, 1.0, height);
        let sun = light.sun * (cloud_forward(light.sun_phase, powder) + powder * light.backscatter.x);
        let moon = light.moon * (cloud_forward(light.moon_phase, powder) + powder * light.backscatter.y);
        var radiance = ambient + (sun + moon) * (beer * terrain);
        // The client exposes a real sky flash, but no bolt position. Scatter
        // its ambient flash through the cloud without inventing a source point.
        radiance += vec3<f32>(0.59, 0.76, 1.0) * light.flash * (0.33 + 0.67 * powder);
        let horizontal = distance * length(ray.xz) / (1.0 + max(position.y - frame.camera_position.y, 0.0) * 0.0025);
        let haze = exp2(-min(0.0006, 1.66 / max(frame.far, 1.0)) * horizontal);
        color += mix(light.horizon, radiance, haze) * alpha * transmittance;
        transmittance *= 1.0 - alpha;
        if transmittance < 0.025 {
            break;
        }
    }
    let distance_fade = 1.0 - smoothstep(select(4400.0, 18700.0, kind == 2u),
        select(11300.0, 45700.0, kind == 2u), range.x);
    let premultiplied = vec4<f32>(color, 1.0 - transmittance) * distance_fade;
    return CloudTrace(premultiplied, vec2<f32>(first_hit, last_hit), premultiplied);
}

fn cloud_high(ray: vec3<f32>, altitude: f32, cirrus: bool, light: CloudLighting) -> vec4<f32> {
    let camera_below = frame.camera_position.y <= altitude;
    let roots = cloud_layer_roots(frame.camera_position.y, ray.y, altitude);
    let distance = select(roots.x, roots.y, camera_below);
    let ground = cloud_layer_roots(frame.camera_position.y, ray.y, 0.0).x;
    if distance <= 0.0 || distance >= 160000.0 || (ground > 1.0 && distance >= ground) {
        return vec4<f32>(0.0);
    }
    let wind = eclipse_cloud_wind();
    let plane = frame.camera_position.xz + ray.xz * distance;
    var opacity: f32;
    if cirrus {
        let coordinate = plane.yx + 6.0 * wind;
        let veil = textureSampleLevel(cloud_noise, cloud_noise_sampler, coordinate * 0.000005, 0.0).r;
        let warp = textureSampleLevel(cloud_noise, cloud_noise_sampler, coordinate * 0.00002, 0.0).rg - 0.5;
        let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler, (plane + 2.0 * wind) / 80000.0, 0.0).b;
        let fold = vec2<f32>(warp.y, -warp.x);
        let main_strands = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            coordinate * 0.00002 + fold * 0.45, 0.0).r;
        let fine_strands = textureSampleLevel(cloud_noise, cloud_noise_sampler,
            coordinate * 0.00008 + fold * 1.24, 0.0).r;
        let shape = saturate((0.07 - broad * 0.40 - veil + main_strands * 0.39 + fine_strands * 0.20) * 3.78);
        opacity = 1.0 - exp(-0.30 * shape / max(0.20, abs(ray.y)));
    } else {
        let shape = eclipse_altostratus_shape(plane);
        opacity = 1.0 - exp(-shape * (0.70 + 0.90 * frame.rain) / max(0.12, abs(ray.y)));
    }
    opacity *= 1.0 - smoothstep(52000.0, 138000.0, distance);
    let forward = (light.sun * light.sun_phase.z + light.moon * light.moon_phase.z) * 0.36;
    let radiance = light.ambient * 0.72 + forward
        + vec3<f32>(0.46, 0.62, 0.90) * light.flash;
    return vec4<f32>(radiance * opacity, opacity);
}

fn cloud_over(front: vec4<f32>, back: vec4<f32>) -> vec4<f32> {
    return front + back * (1.0 - front.a);
}

fn cloud_combine(front: CloudTrace, back: CloudTrace) -> CloudTrace {
    let close = front.foreground.a > 0.006 && front.depth.x > 0.0;
    return CloudTrace(cloud_over(front.color, back.color), select(back.depth, front.depth, close),
        select(back.foreground, front.foreground, close));
}

fn cloud_along(ray: vec3<f32>, jitter: f32) -> CloudTrace {
    let orbit = eclipse_orbit(eclipse_mode);
    let light = cloud_ambient(ray, orbit);
    var high = cloud_high(ray, CLOUD_ALTOSTRATUS, false, light);
    high = cloud_over(high, cloud_high(ray, CLOUD_CIRRUS, true, light));
    let small_range = cloud_layer_range(ray, ECLIPSE_CLOUD_SMALL, 14200.0);
    let large_range = cloud_layer_range(ray, ECLIPSE_CLOUD_LARGE, 16000.0);
    let small_front = small_range.x <= large_range.x;
    let first = select(1u, 0u, small_front);
    let front_bounds = select(ECLIPSE_CLOUD_LARGE, ECLIPSE_CLOUD_SMALL, small_front);
    let front_range = select(large_range, small_range, small_front);
    var lower = cloud_march(ray, front_range, front_bounds, first, jitter, light);
    if lower.color.a < 0.975 {
        let back_bounds = select(ECLIPSE_CLOUD_SMALL, ECLIPSE_CLOUD_LARGE, small_front);
        let back_range = select(small_range, large_range, small_front);
        let back = cloud_march(ray, back_range, back_bounds, 1u - first, fract(jitter + 0.414214), light);
        lower = cloud_combine(lower, back);
    }
    if frame.thunder > 0.08 && (lower.color.a < 0.975 || frame.camera_position.y >= CLOUD_STORM.x) {
        let storm_range = cloud_layer_range(ray, CLOUD_STORM, 46400.0);
        let storm = cloud_march(ray, storm_range, CLOUD_STORM, 2u, fract(jitter + 0.732051), light);
        if frame.camera_position.y >= CLOUD_STORM.x {
            lower = cloud_combine(storm, lower);
        } else {
            lower = cloud_combine(lower, storm);
        }
    }
    lower.color = cloud_over(lower.color, high);
    return lower;
}

fn compute(input: ComputeInput) {
    if !input.in_bounds || !clouds_on || frame.dimension != 0 {
        return;
    }
    let size = cloud_grid_size();
    let cell = vec2<i32>(input.cell.xy);
    if any(input.cell.xy >= vec2<u32>(size)) {
        return;
    }
    let uv = (vec2<f32>(cell) + 0.5) / size;
    let ndc = (uv - 0.5) * vec2<f32>(2.0, -2.0);
    let near = frame.projection_inverse * vec4<f32>(ndc, 0.5, 1.0);
    let far = frame.projection_inverse * vec4<f32>(ndc, 0.008, 1.0);
    let ray = unit((frame.view_inverse * vec4<f32>(far.xyz / far.w - near.xyz / near.w, 0.0)).xyz);
    let noise_cell = cell % vec2<i32>(textureDimensions(cloud_noise));
    let jitter = 0.5 + (textureLoad(cloud_noise, noise_cell, 0).a - 0.5) * 0.20;
    // Iris bends the ray slightly near the ground to lift the cloud deck
    // from the horizon. Fade that bias before clouds can intersect terrain.
    let lift = 0.03 * (1.0 - smoothstep(100.0, 220.0, frame.camera_position.y));
    let cloud = cloud_along(unit(ray + vec3<f32>(0.0, lift, 0.0)), jitter);
    textureStore(cloud_view, cell, cloud.color);
    let depth_weight = select(0.0, cloud.foreground.a, cloud.depth.x > 0.0);
    textureStore(cloud_distance, cell, vec4<f32>(cloud.depth * depth_weight, depth_weight, 0.0));
    textureStore(cloud_foreground, cell, select(vec4<f32>(0.0), cloud.foreground, depth_weight > 0.0));
}
