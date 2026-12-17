// Both dimension volumes use adjacent G/R slices in the same 512 x 512 noise atlas.
// The largest stored value in these two channels is 164/255. This bound lets
// either march reject empty cells before fetching high-frequency erosion.
const ECLIPSE_FOG_NOISE_LIMIT = 0.644;

fn eclipse_volume_noise(position: vec3<f32>) -> f32 {
    let q = position * vec3<f32>(0.5, 1.0, 0.5) / 18.0;
    let cell = floor(q);
    let fraction = q - cell;
    let blend = fraction * fraction * (3.0 - 2.0 * fraction);
    let uv = (cell.xz + blend.xz + vec2<f32>(0.0, cell.y * 193.0)) / 512.0;
    let slices = textureSampleLevel(cloud_noise, cloud_noise_sampler, uv, 0.0).gr;
    return mix(slices.x, slices.y, blend.y);
}

fn nether_plume_density(point: vec3<f32>) -> f32 {
    let altitude = max(point.y - 30.0, 0.0) / 15.0;
    let rise = pow(altitude, 2.1);
    let broad = textureSampleLevel(cloud_noise, cloud_noise_sampler, (point.xz + rise) / 256.0, 0.0).b;
    let floor_gap = max(0.0, 0.3 - exp(-6.0 * broad));
    let upper = exp(-max(100.0 - point.y, 0.0) / 15.0);
    let lower = exp(-max(point.y - 31.0, 0.0) * (2.0 / 3.0)) - 0.5 * floor_gap;
    let plume = broad * broad;
    if lower <= 0.0 && upper <= plume * (0.7 * (1.0 - ECLIPSE_FOG_NOISE_LIMIT)) {
        return 0.0;
    }
    let position = point * vec3<f32>(1.0, 1.0 / 48.0, 1.0) * 400.0 - 10.0 * (frame.time + rise);
    let erosion = eclipse_volume_noise(position) * 0.7 + 0.3;
    return max((upper - plume * (1.0 - erosion)) * 2.0, saturate(lower * erosion));
}

// Shared by the Nether light probes and the visible fog pass.
// A zero offset samples the geometric midpoint of every interval.
fn nether_fog_along(ray: vec3<f32>, distance: f32, jitter: f32) -> vec4<f32> {
    let inverse_range = 1.0 / max(frame.render_distance, 1.0);
    // The original gl_Fog.color is in display gamma. Horizon supplies linear RGB.
    let fog = pow(max(frame.fog_color, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.2));
    let haze_color = normalize(fog + 1e-6) * 0.25;
    let steps = select(10u, 16u, cloud_quality > 0u);
    let log_step = log(11.0) / f32(steps);
    let ratio = exp(log_step);
    let scale = distance * 0.1;
    var interval = exp(log_step * (0.5 + jitter));
    var scattered = vec3<f32>(0.0);
    var transmission = 1.0;
    for (var i = 0u; i < steps; i += 1u) {
        let travel = (interval - 1.0) * scale;
        let step = interval * log_step * scale;
        let point = frame.camera_position + ray * travel;

        // The three terms match the Eclipse model: warm plumes, additive biome
        // haze and neutral absorbing smoke that thickens near the ceiling.
        let height = saturate((100.0 - point.y) / 30.0);
        if height > 0.0 && transmission > 0.0001 {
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
        interval *= ratio;
    }
    return vec4<f32>(scattered, transmission);
}
