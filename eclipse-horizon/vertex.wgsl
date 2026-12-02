fn bend_tuft(input: VertexInput, world: vec3<f32>) -> vec3<f32> {
    let height = fract(world.y + 0.0001);
    let tip = saturate(1.0 - input.uv.y);
    let distance_fade = 1.0 - smoothstep(18.0, 34.0, length(input.position));
    var p = input.position - vec3<f32>(0.0, height * (1.0 - distance_fade), 0.0);
    if wind_on && distance_fade > 0.0 {
        let phase = frame.time * 2.3 + dot(world.xz, vec2<f32>(0.74, 0.66));
        let gust = sin(frame.time * 1.15 + dot(world.xz, vec2<f32>(0.17, 0.08)));
        let wind = vec2<f32>(sin(phase), 0.52 * cos(phase * 1.23)) * (0.080 + 0.047 * gust + frame.rain * 0.056);
        let radial = length(input.position.xz);
        let underfoot = (1.0 - smoothstep(0.26, 1.02, radial)) * (1.0 - smoothstep(0.32, 1.05, abs(input.position.y + 1.47)));
        let touch = input.position.xz / max(0.15, radial) * underfoot * 0.32;
        let flex = (wind + touch) * tip * tip * distance_fade;
        p += vec3<f32>(flex.x, -underfoot * height * 0.72, flex.y);
    }
    return p;
}

fn vertex(input: VertexInput) -> vec3<f32> {
    if water_large_waves && input.fluid == 1u && frame.dimension == 0 && frame.has_reflection == 1u {
        let water_position = input.position + frame.camera_position;
        let plane_match = 1.0 - smoothstep(0.10, 0.46, abs(water_position.y - frame.water_plane));
        let water_fade = plane_match * smoothstep(0.82, 0.99, input.light.y)
            * (1.0 - smoothstep(18.0, 64.0, length(input.position)));
        if water_fade > 0.001 {
            let first = dot(water_position.xz, vec2<f32>(0.36, 0.24)) - frame.time * 1.67;
            let second = dot(water_position.xz, vec2<f32>(-0.22, 0.48)) - frame.time * 1.23;
            let height = (0.092 * sin(first) + 0.060 * sin(second)) * water_fade * water_wave_strength;
            return input.position + vec3<f32>(0.0, height, 0.0);
        }
    }
    if input.material == 6u {
        return bend_tuft(input, input.position + frame.camera_position);
    }
    if !wind_on || input.material < 1u || input.material > 4u || input.fluid != 0u {
        return input.position;
    }
    let world = input.position + frame.camera_position;
    let distance_fade = 1.0 - smoothstep(34.0, 96.0, length(input.position));
    let time = frame.time;
    let gust = 0.56 + 0.44 * sin(dot(world.xz, vec2<f32>(0.053, 0.072)) + time * 1.13);
    if input.material == 1u {
        // World-coordinate input keeps adjoining leaf faces attached to each other.
        let leaf = dot(world, vec3<f32>(0.91, 0.78, -0.37)) + time * 2.0;
        return input.position + vec3<f32>(sin(leaf), cos(leaf * 1.4), cos(leaf)) * gust * distance_fade * 0.034;
    }
    var tip = saturate(1.0 - input.uv.y);
    if input.material == 3u {
        tip *= 0.5;
    } else if input.material == 4u {
        tip = 0.5 + 0.5 * tip;
    }
    let stem = dot(world.xz, vec2<f32>(0.69, 0.83)) + time * 2.45;
    let strength = tip * tip * (0.074 + 0.14 * gust + 0.072 * frame.rain) * distance_fade;
    return input.position + vec3<f32>(sin(stem), -0.14 * gust, cos(stem * 1.17) * 0.56) * strength;
}
