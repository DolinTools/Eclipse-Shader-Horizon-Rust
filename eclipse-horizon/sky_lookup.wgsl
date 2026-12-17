// The first and last columns agree. Keep the half texel inset when using
// Horizon's repeating sky sampler so the zenith cannot wrap to the ground.
fn sky_uv(ray: vec3<f32>) -> vec2<f32> {
    let horizontal = select(vec2<f32>(0.0, -1.0), ray.xz, dot(ray.xz, ray.xz) > 1e-12);
    let longitude = atan2(-horizontal.x, -horizontal.y) / TAU;
    let latitude = asin(clamp(ray.y, -1.0, 1.0)) * (2.0 / PI);
    let coords = vec2<f32>(longitude, sign(latitude) * sqrt(abs(latitude)) * 0.5) + 0.5;
    return (coords * vec2<f32>(256.0, 128.0) + 0.5) / vec2<f32>(257.0, 129.0);
}

fn eclipse_atmosphere(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    return textureSampleLevel(sky_radiance, cloud_noise_sampler, sky_uv(ray), 0.0).rgb;
}

fn overworld_air(ray: vec3<f32>, orbit: EclipseOrbit) -> vec3<f32> {
    return eclipse_atmosphere(ray, orbit);
}
