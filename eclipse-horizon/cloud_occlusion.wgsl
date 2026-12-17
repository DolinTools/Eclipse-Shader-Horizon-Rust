fn cloud_scene_overlay(color: vec3<f32>, input: PostInput) -> vec3<f32> {
    if !clouds_on || frame.dimension != 0 || frame.eye_in != 0u || input.depth <= 0.0 {
        return color;
    }
    // No scene pixel can intersect the lowest cloud at this distance.
    if frame.camera_position.y + frame.far < ECLIPSE_CLOUD_SMALL.x - 1.0 {
        return color;
    }
    let position = view_position(input.uv, input.depth);
    if frame.camera_position.y + max(0.0, position.y) < ECLIPSE_CLOUD_SMALL.x - 4.0 {
        return color;
    }
    // Depth is premultiplied by first-layer opacity so empty texels don't
    // drag the distance toward the camera along the contour of a cloud.
    let uv = cloud_texture_uv(input.uv);
    let cloud_depth = textureSampleLevel(cloud_layers, linear_sampler, cloud_layer_uv(uv, false), 0.0);
    if cloud_depth.z < 0.006 {
        return color;
    }
    let extent = cloud_depth.xy / cloud_depth.z;
    let distance = length(position);
    if distance <= extent.x {
        return color;
    }
    let cloud = textureSampleLevel(cloud_layers, linear_sampler, cloud_layer_uv(uv, true), 0.0);
    let inside = saturate((distance - extent.x) / max(8.0, extent.y - extent.x));
    let opacity = 1.0 - pow(max(0.004, 1.0 - cloud_depth.z), inside);
    return color * (1.0 - opacity) + cloud.rgb * (opacity / max(cloud.a, 0.006));
}
