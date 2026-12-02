fn nether_plume_density(point: vec3<f32>) -> f32 {
    let altitude = max(point.y - 30.0, 0.0) / 15.0;
    let rise = altitude * altitude;
    let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler, (point.xz + rise) / 256.0, 0.0).b;
    let floor_gap = max(0.0, 0.3 - exp(-6.0 * broad));

    let erosion_position = (point * vec3<f32>(1.0, 1.0 / 48.0, 1.0) * 400.0 - 10.0 * (frame.time + rise))
        * vec3<f32>(1.0 / 36.0, 1.0 / 18.0, 1.0 / 36.0);
    let layer = floor(erosion_position.y);
    let layer_fraction = fract(erosion_position.y);
    let blend = layer_fraction * layer_fraction * (3.0 - 2.0 * layer_fraction);
    let erosion_uv = (erosion_position.xz + vec2<f32>(0.0, layer * 193.0)) / 512.0;
    let slices = textureSampleLevel(cloud_noise, cloud_noise_sampler, erosion_uv, 0.0).gr;
    let erosion = mix(slices.x, slices.y, blend) * 0.7 + 0.3;

    let upper = exp(-max(100.0 - point.y, 0.0) / 15.0);
    let lower = exp(-max(point.y - 31.0, 0.0) * (2.0 / 3.0));
    return max((upper - broad * broad * (1.0 - erosion)) * 2.0, saturate((lower - 0.5 * floor_gap) * erosion));
}

fn nether_volume(input: PostInput) -> vec4<f32> {
    let restriction = max(frame.blindness, frame.darkness);
    let visibility = 1.0 - smoothstep(0.03, 0.80, restriction);
    let endpoint = view_position(input.uv, max(input.depth, 0.00005));
    let distance = min(length(endpoint), min(frame.render_distance, 192.0));
    if distance < 0.05 || visibility <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let ray = unit(endpoint);
    let jitter = mix(0.26, 0.74, hash21(floor(input.pixel)));
    let inverse_range = 1.0 / max(frame.render_distance, 1.0);
    let haze_color = unit(frame.fog_color + 0.00001) * 0.25;
    // Ten exponentially spaced intervals at quarter width and height.
    // Short intervals near the eye hold the plume silhouette in motion.
    let ratio = 1.270981615; // 11^(1/10)
    var interval = 1.0;
    var scattered = vec3<f32>(0.0);
    var transmission = 1.0;
    for (var i = 0u; i < 10u; i += 1u) {
        let next = interval * ratio;
        let travel = (mix(interval, next, jitter) - 1.0) * distance * 0.1;
        let step = (next - interval) * distance * 0.1;
        let point = frame.camera_position + ray * travel;

        // The three terms match the Eclipse model: warm plumes, additive biome
        // haze and neutral absorbing smoke that thickens near the ceiling.
        let height = saturate((100.0 - point.y) / 30.0);
        if height > 0.01 {
            let mass = nether_plume_density(point);
            let fade = saturate(1.0 - travel * inverse_range);
            let fade2 = fade * fade;
            let height2 = height * height;
            let density = min(mass * height2 * height2, fade2 * fade2 * fade);
            let plume_transmission = exp(-density * step);
            let clear = saturate(travel / 24.0);
            let ember = vec3<f32>(0.25, 0.10, 0.05) * exp(-15.0 * mass) * (0.10 + 0.90 * clear * clear);
            scattered += ember * (1.0 - plume_transmission) * transmission;
            transmission *= plume_transmission;
        }

        let haze = 1.0 - exp(-0.001 * step);
        scattered += haze_color * haze * transmission;

        let ceiling = saturate((point.y - 40.0) / 50.0);
        let smoke_transmission = exp(-0.001 * ceiling * ceiling * ceiling * step);
        scattered += vec3<f32>(0.1) * (1.0 - smoke_transmission) * (0.5 + 0.5 * transmission);
        transmission *= smoke_transmission;
        interval = next;
    }
    return vec4<f32>(scattered * visibility, mix(1.0, transmission, visibility));
}
