const END_VORTEX_LIGHT = vec3<f32>(0.0, 200.0, 0.0);
const END_VORTEX_COLOR = vec3<f32>(0.5, 0.4, 1.0);
const END_FLASH_COLOR = vec3<f32>(0.75, 0.5, 1.0);

fn end_fog_noise(position: vec3<f32>) -> f32 {
    let q = position * vec3<f32>(0.5, 1.0, 0.5) / 18.0;
    let cell = floor(q);
    let fraction = q - cell;
    let blend = fraction * fraction * (3.0 - 2.0 * fraction);
    let uv = (cell.xz + blend.xz + vec2<f32>(0.0, cell.y * 193.0)) / 512.0;
    let slices = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv, 0.0).gr;
    return mix(slices.x, slices.y, blend.y);
}

fn end_storm_density(world: vec3<f32>, erosion_detail: f32) -> f32 {
    let from_center = world - vec3<f32>(0.0, 100.0, 0.0);
    let radius = length(world.xz);
    let void_fog = exp2(-sqrt(max(world.y + 60.0, 0.0)));
    let cavity = max(1.0 - length(vec3<f32>(world.x, from_center.y * 0.8, world.z)) / 95.0, 0.0) * 5.0;
    let ring = vec2<f32>(radius - 150.0, from_center.y * 0.8);
    let torus = 1.0 - saturate((dot(ring, ring) - 150.0) / 3750.0);
    let vortex = 1.0 - smoothstep(296.0, 304.0, length(world));
    let gain = mix(2.0, 1.0, vortex);
    // The center and its ring can already exclude any possible density.
    if cavity + torus >= gain {
        return void_fog;
    }
    var sample_pos = world * vec3<f32>(1.0, 1.0 / 48.0, 1.0);
    let swirl = saturate(sqrt(max(length(from_center) / 200.0 - 1.0, 0.0)));
    if swirl < 1.0 {
        let angle = 2.39996 + sample_pos.y / 1.5 + frame.time / 50.0;
        let s = sin(angle);
        let c = cos(angle);
        let spun = vec2<f32>(sample_pos.x * c - sample_pos.z * s, sample_pos.x * s + sample_pos.z * c);
        let azimuth = mix(spun, sample_pos.xz, swirl);
        sample_pos = vec3<f32>(azimuth.x, sample_pos.y, azimuth.y);
    }
    let body = end_fog_noise(sample_pos * 12.0);
    let mass = exp(-body * mix(10.0, 4.0, vortex)) * gain - cavity - torus;
    if mass <= 0.0 {
        return void_fog;
    }
    // Average the unresolved erosion instead of letting it flicker between rays.
    var erosion = 0.764;
    if erosion_detail > 0.0 {
        let fine = end_fog_noise((sample_pos - frame.time / 18.0) * (124.0 + (1.0 - body) * 7.0));
        erosion = mix(erosion, 1.0 - fine, erosion_detail);
    }
    return max(mass - 0.32 * erosion, 0.0) + void_fog;
}

fn end_storm_light(world: vec3<f32>, density: f32,
                   flash_source: vec3<f32>, flash: f32) -> vec3<f32> {
    let vortex = 1.0 - smoothstep(296.0, 304.0, length(world));
    if vortex <= 0.0 && flash <= 0.002 {
        return vec3<f32>(0.0);
    }
    let toward_light = mix(flash_source, END_VORTEX_LIGHT, vortex) - world;
    let distance = length(toward_light);
    if distance > 255.0 {
        return vec3<f32>(0.0);
    }
    let phase = 100.0 * exp(-distance / 25.0);
    var shadow = end_storm_density(world + toward_light * 0.05, 0.0)
        + end_storm_density(world + toward_light * 0.30, 0.0);
    if cloud_quality > 0u {
        shadow += end_storm_density(world + toward_light * 0.55, 0.0);
    }
    let direct = phase * exp(-7.0 * shadow);
    let indirect = phase * min(phase, 16.0) * (1.0 - exp(-density * density))
        * (1.0 - exp(-shadow * vec3<f32>(0.6, 2.0, 2.0)));
    let light = mix(END_FLASH_COLOR * flash, END_VORTEX_COLOR, vortex);
    return light * 0.25 * (min(direct, 18.0) + indirect);
}

fn end_volume(input: PostInput) -> vec4<f32> {
    if !clouds_on || frame.eye_in != 0u || frame.blindness >= 0.8 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let ray = unit(view_position(input.uv, 0.001) - view_position(input.uv, 0.5));
    var limit = mix(380.0, 300.0, ray.y * ray.y);
    if input.depth > 0.0 {
        limit = min(limit, length(view_position(input.uv, input.depth)));
    }
    let steps = select(select(10u, 14u, cloud_quality > 0u), 18u, cloud_quality == 2u);
    let reciprocal_count = 1.0 / f32(steps);
    let noise_cell = vec2<i32>(input.pixel) % vec2<i32>(textureDimensions(cloud_noise));
    let jitter = 0.035 * (textureLoad(cloud_noise, noise_cell, 0).a - 0.5);
    let pixel_cone = 8.0 / max(1.0, frame.resolution.y * abs(frame.projection[1].y));
    let lightning = textureLoad(lightning_state, vec2<i32>(0), 0);
    let seed = lightning.b * 717.0;
    let flash_cell = (floor(frame.camera_position / 200.0) + 0.5) * 200.0;
    let flash_offset = vec3<f32>(hash21(vec2<f32>(seed, 1.0)), hash21(vec2<f32>(seed, 23.0)),
        hash21(vec2<f32>(seed, 131.0))) * 5.0 - 2.5;
    let flash_source = flash_cell + flash_offset;
    let sky_phase = 0.5 + 5.0 * pow(ray.y * 0.5 + 0.5, 4.0);
    let haze_color = vec3<f32>(0.37, 0.32, 0.75) * (sky_phase * 0.05);
    let tint = 1.0 - max(frame.blindness, frame.darkness);
    let segment_growth = pow(11.0, reciprocal_count);
    var segment = 1.0;
    var scatter = vec3<f32>(0.0);
    var transmittance = 1.0;
    for (var i = 0u; i < steps; i += 1u) {
        let length_step = (segment_growth - 1.0) * segment * (limit / 10.0);
        let strata = 0.50 + jitter + 0.19 * (fract(f32(i) * 0.618034) - 0.5);
        let distance = (segment - 1.0) * (limit / 10.0) + length_step * strata;
        let point = frame.camera_position + ray * distance;
        let detail = 1.0 - smoothstep(0.15, 0.47, distance * pixel_cone);
        let density = end_storm_density(point, detail);
        let clearing = saturate(distance / 100.0);
        let extinction = min(density, clearing * clearing);
        let opacity = 1.0 - exp(-extinction * length_step);
        if opacity > 0.0003 {
            let ambient = vec3<f32>(0.3, 0.35, 1.0) * (0.002 + 0.018 * exp(-density * density * 50.0));
            let light = end_storm_light(point, density, flash_source, lightning.r);
            scatter += (ambient + light) * (transmittance * opacity);
            transmittance *= 1.0 - opacity;
        }
        scatter += haze_color * ((1.0 - exp(-0.001 * length_step)) * transmittance);
        if transmittance < 0.008 {
            break;
        }
        segment *= segment_growth;
    }
    return vec4<f32>(scatter * tint, transmittance);
}
