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
    let upright = input.material >= 2u && input.material <= 4u;
    if !wind_on || (!upright && input.material != 1u && input.material != 9u) || input.fluid != 0u {
        return input.position;
    }
    let world = input.position + frame.camera_position;
    let fade = 1.0 - smoothstep(48.0, 64.0, length(input.position));
    if fade <= 0.0 {
        return input.position;
    }
    // Eclipse all_solid.vsh: a broad travelling gust modulates each axis of
    // the canopy independently. Use the same displacement in the shadow pass.
    let magnitude = (0.72 + 0.5 * sin(frame.time + dot(world, vec3<f32>(0.005)))) * 0.065 * fade;
    let phase = 150.796447372 * frame.time;
    if input.material == 1u {
        let motion = sin(phase * 1.5 * vec3<f32>(0.0063, 0.0224, 0.0015) - world);
        return input.position + motion * vec3<f32>(1.0, 0.2, 1.0) * (magnitude * input.light.y);
    }
    // The upper block of a tall plant moves as a whole. Its bottom and the
    // lower block's tips share the same phase and the same displacement.
    let tip = select(saturate(1.0 - input.uv.y), 1.0, input.material == 4u);
    let flexible = select(tip, saturate(input.uv.y), input.material == 9u);
    let motion = sin(phase * 4.0 * vec2<f32>(0.0063, 0.0015) - world.xz + world.y * 0.05) + 0.1;
    let bend = motion * (magnitude * flexible * max(input.light.y, 0.5));
    return input.position + vec3<f32>(bend.x, -length(bend), bend.y);
}
