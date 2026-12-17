// cloud_view and each half of cloud_layers share the same active rectangle.
// Clamp to texel centers before addressing either half, even at low quality.
const CLOUD_TEXTURE_SIZE = vec2<f32>(960.0, 540.0);
const CLOUD_ATLAS_SIZE = vec2<f32>(960.0, 588.0);
const CLOUD_MOON_TINT = vec3<f32>(0.763585, 0.816379, 1.0); // 8000 K, linear RGB

// Rows 544..587 hold Eclipse's upper reflection hemisphere. Three 257x44
// strips share one latitude row at each join for hardware interpolation.
// The four padding rows align the first probe workgroup with the atlas.
fn cloud_probe_width() -> u32 {
    return 128u + min(2u, cloud_quality) * 64u;
}

fn cloud_probe_uv(ray: vec3<f32>) -> vec2<f32> {
    let horizontal = select(vec2<f32>(0.0, -1.0), ray.xz, dot(ray.xz, ray.xz) > 1e-12);
    let longitude = atan2(-horizontal.x, -horizontal.y) / TAU + 0.5;
    let latitude = asin(saturate(ray.y)) / PI;
    let pixel = vec2<f32>(longitude, latitude) * f32(cloud_probe_width());
    let strip = floor(pixel.y / 43.0);
    let offset = vec2<f32>(strip * 257.0, 544.0 - strip * 43.0);
    return (pixel + offset + 0.5) / CLOUD_ATLAS_SIZE;
}

fn eclipse_aurora_amount(orbit: EclipseOrbit) -> f32 {
    if !aurora_on || frame.precipitation != 2u {
        return 0.0;
    }
    let darkness = 1.0 - smoothstep(-0.1, 0.0, eclipse_sun_direction().y);
    let moon = 1.0 - smoothstep(0.0, 0.1, orbit.moon.y);
    return darkness * moon;
}

fn cloud_grid_size() -> vec2<f32> {
    let resolution = max(frame.resolution, vec2<f32>(1.0));
    let limit = select(select(vec2<f32>(320.0, 180.0), vec2<f32>(640.0, 360.0), cloud_quality > 0u),
        CLOUD_TEXTURE_SIZE, cloud_quality == 2u);
    var fraction = 0.25;
    if cloud_quality == 1u {
        fraction = 1.0 / 3.0;
    }
    if cloud_quality == 2u {
        fraction = 0.5;
    }
    let scale = min(fraction, min(limit.x / resolution.x, limit.y / resolution.y));
    return clamp(round(resolution * scale), vec2<f32>(1.0), limit);
}

fn cloud_texture_uv(uv: vec2<f32>) -> vec2<f32> {
    let size = cloud_grid_size();
    return clamp(uv * size, vec2<f32>(0.5), size - 0.5) / CLOUD_TEXTURE_SIZE;
}

// The left half holds depth and the wind stamp. The right half holds
// premultiplied foreground radiance and opacity for terrain intersections.
fn cloud_layer_uv(view_uv: vec2<f32>, foreground: bool) -> vec2<f32> {
    return vec2<f32>(view_uv.x * 0.5 + select(0.0, 0.5, foreground), view_uv.y);
}
