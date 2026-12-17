// A sky-view table in linear light, integrated once before drawing the scene.
// Based on Eclipse's ROBOBO_sky.glsl and prepare4.fsh. All lengths are in km.
// Quadratic elevation spacing puts most of the angular resolution near the
// twilight band. Integration points are deterministic on a stationary camera.
fn light_depth(position: vec3<f32>, light: vec3<f32>) -> vec3<f32> {
    let radial = dot(position, light);
    let r = ECLIPSE_PLANET_RADIUS + 110.0;
    let travel = sqrt(max(0.0, radial * radial + r * r - dot(position, position))) - radial;
    let step = max(0.0, travel * 0.25);
    let delta = light * step;
    var sample_point = position + 0.5 * delta;
    var air = vec3<f32>(0.0);
    for (var j = 0u; j < 4u; j++) {
        air += atmosphere_density(length(sample_point) - ECLIPSE_PLANET_RADIUS);
        sample_point += delta;
    }
    return exp(-atmosphere_extinction(air * step) * 1.44269504);
}

fn scattering_phase(cosine: f32) -> vec2<f32> {
    return vec2<f32>(0.28 + 0.1 * cosine, 0.25 * eclipse_phase(cosine, 0.8)) / PI;
}

fn sky_integral(ray: vec3<f32>, orbit: EclipseOrbit, multiple: vec3<f32>) -> vec3<f32> {
    let sun = eclipse_sun_direction();
    let start = vec3<f32>(0.0, atmosphere_radius(), 0.0);
    let span = atmosphere_span(start.y, ray.y);
    let steps = 12u;
    let ds = (span.y - span.x) / f32(steps);
    let relative_height = saturate((frame.camera_position.y - ECLIPSE_CLOUD_SMALL.x) / 100.0);
    let ground_low = max(0.0, 0.1 - 5.0 * ray.y);
    let ground_high = max(0.0, 0.1 - 10.0 * ray.y);
    let ground = mix(exp(-100.0 * ground_low * ground_low), exp(-ground_high * ground_high), relative_height);
    let eclipse = mix(1.0, 1.0 - orbit.dimming, smoothstep(-1.0, 0.175, ray.y));
    let sun_phase = scattering_phase(clamp(dot(ray, sun), -1.0, 1.0)) * (ground * eclipse);
    let moon_phase = scattering_phase(clamp(dot(ray, orbit.moon), -1.0, 1.0));
    let high = 3.0 * saturate(pow(max(0.0, sun.y + 0.6), 5.0));
    let low_sun = clamp((1.0 - abs(sun.y)) * 3.0 - high, 1.0, 2.0);
    let moon_tint = vec3<f32>(0.763585, 0.816379, 1.0) * (600.0 * 0.5 / 32000.0);
    let solar_tint = ECLIPSE_DAYLIGHT * (128000.0 / 32000.0);
    let visible_sun = sun.y > -0.25 && ground > 0.0001;
    let visible_moon = orbit.moon.y > -0.20;
    var transmitted = vec3<f32>(1.0);
    var total = vec3<f32>(0.0);
    // Average of Eclipse's jitter interval [0, 0.34].
    var point = start + ray * (span.x + ds * 0.17);
    for (var i = 0u; i < steps; i++) {
        let air = atmosphere_density(length(point) - ECLIPSE_PLANET_RADIUS) * ds;
        let depth = atmosphere_extinction(air);
        let step_transmission = exp(-depth);
        let fraction = min(vec3<f32>(1.0), (1.0 - step_transmission) / max(depth, vec3<f32>(1e-7)));
        let visibility = transmitted * fraction;
        let rayleigh = ECLIPSE_RAYLEIGH * air.x * visibility;
        let mie = ECLIPSE_MIE * air.y * visibility;
        if visible_sun {
            total += (rayleigh * sun_phase.x + mie * sun_phase.y) * light_depth(point, sun) * solar_tint;
        }
        if visible_moon {
            total += (rayleigh * moon_phase.x + mie * moon_phase.y) * light_depth(point, orbit.moon) * moon_tint;
        }
        total += (rayleigh + mie) * (low_sun * multiple);
        transmitted *= step_transmission;
        if max(transmitted.r, max(transmitted.g, transmitted.b)) < 0.0002 {
            break;
        }
        point += ray * ds;
    }
    let below_clouds = 1.0 - saturate((frame.camera_position.y - ECLIPSE_CLOUD_SMALL.x) * 0.005);
    let rain_angle = saturate(0.9 - ray.y);
    let rain_cover = (1.0 - exp(-5.0 * rain_angle * rain_angle)) * frame.rain * below_clouds;
    return mix(total, multiple * (transmitted * 0.7 + 0.3), rain_cover);
}

fn compute(input: ComputeInput) {
    if !input.in_bounds || frame.dimension != 0 {
        return;
    }
    let p = vec2<f32>(input.cell.xy) / vec2<f32>(256.0, 128.0) - 0.5;
    let pitch = p.y * abs(p.y) * (2.0 * PI);
    let longitude = p.x * TAU;
    let ray = vec3<f32>(-sin(longitude) * cos(pitch), sin(pitch), -cos(longitude) * cos(pitch));
    let history = textureLoad(lightning_state_previous, vec2<i32>(4, 0), 0);
    let sun = eclipse_sun_direction();
    let day = smoothstep(-0.16, 0.25, sun.y);
    let fall_back = mix(vec3<f32>(0.00058, 0.00082, 0.0014), vec3<f32>(0.086, 0.132, 0.214), day);
    // 1.5 * 1200 / 150 * 2000 / 32000 = 0.75. Reuse the preceding sky probe
    // for the higher orders of scattering, except on a time jump or a reset.
    let prior = history.w > 0.0 && abs(history.w - (sun.y + 2.0)) < 0.04;
    let background = select(fall_back, history.rgb * 0.75, prior);
    let color = sky_integral(ray, eclipse_orbit(eclipse_mode), background);
    textureStore(sky_radiance, vec2<i32>(input.cell.xy), vec4<f32>(max(color, vec3<f32>(0.0)), 1.0));
}
