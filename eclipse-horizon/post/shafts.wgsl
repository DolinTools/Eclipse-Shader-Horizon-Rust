fn post(input: PostInput) -> vec4<f32> {
    if frame.eye_in != 0u || frame.blindness >= 0.8 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    if frame.dimension == 1 {
        return end_volume(input);
    }
    if frame.dimension == -1 {
        return nether_volume(input);
    }
    if frame.dimension != 0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let dust = select(0.0, smoothstep(0.27, 0.92, frame.thunder) * (1.0 - smoothstep(0.03, 0.22, frame.downfall)),
        dust_storms && frame.precipitation == 0u && frame.temperature > 0.84);
    let snow = select(0.0, smoothstep(0.24, 0.88, frame.rain) * (0.55 + 0.45 * frame.thunder),
        snow_storms && frame.precipitation == 2u);
    if shafts_strength <= 0.0 && dust <= 0.0 && snow <= 0.0 && !camera_torch {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let orbit = eclipse_orbit(eclipse_mode);
    let near_point = view_position(input.uv, 0.5);
    let horizon_point = view_position(input.uv, max(input.depth, 0.000001));
    let ray = unit(horizon_point - near_point);
    var limit = min(length(horizon_point - near_point), max(frame.render_distance, 16.0));
    if clouds_on && frame.camera_position.y + max(ray.y, 0.0) * limit >= ECLIPSE_CLOUD_SMALL.x {
        let uv = cloud_layer_uv(cloud_texture_uv(input.uv), false);
        let cloud = textureSampleLevel(cloud_layers, linear_sampler, uv, 0.0);
        if cloud.z > 0.01 {
            limit = mix(limit, min(limit, max(0.0, cloud.x / cloud.z)), saturate(cloud.z));
        }
    }
    let jitter = 0.36 + 0.28 * hash21(floor(input.pixel));
    let torch_beam = select(0.0, smoothstep(0.90, 0.985, dot(ray, -frame.view_inverse[2].xyz)), camera_torch);
    return overworld_volume(near_point, ray, limit, jitter, orbit, dust, snow, torch_beam, false);
}
