const CLOUD_TEXTURE_SIZE = vec2<f32>(640.0, 360.0);

fn cloud_grid_size() -> vec2<f32> {
    let resolution = max(frame.resolution, vec2<f32>(1.0));
    let limit = select(select(vec2<f32>(320.0, 180.0), vec2<f32>(480.0, 270.0), cloud_quality > 0u),
        CLOUD_TEXTURE_SIZE, cloud_quality == 2u);
    let scale = min(select(0.25, 1.0 / 3.0, cloud_quality == 2u), min(limit.x / resolution.x, limit.y / resolution.y));
    return clamp(round(resolution * scale), vec2<f32>(1.0), limit);
}

fn cloud_texture_uv(uv: vec2<f32>) -> vec2<f32> {
    let size = cloud_grid_size();
    return clamp(uv * size, vec2<f32>(0.5), size - 0.5) / CLOUD_TEXTURE_SIZE;
}
