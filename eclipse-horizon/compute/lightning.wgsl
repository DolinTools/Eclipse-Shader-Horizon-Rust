// The first texel holds the flash detector. The others share direct and
// ambient radiance, with surface precipitation history in two alpha channels.
fn solar_probe(sun: vec3<f32>) -> vec3<f32> {
    if sun.y <= -0.12 {
        return vec3<f32>(0.0);
    }
    let radius = atmosphere_radius();
    let span = atmosphere_span(radius, sun.y);
    let step = (span.y - span.x) / 25.0;
    var p = UP * radius + sun * span.x;
    var mass = vec3<f32>(0.0);
    for (var i = 0u; i < 25u; i++) {
        mass += atmosphere_density(length(p) - ECLIPSE_PLANET_RADIUS);
        p += sun * step;
    }
    return 2.0 * ECLIPSE_DAYLIGHT * exp(-atmosphere_extinction(mass * step));
}

fn hemisphere_ray(i: u32) -> vec3<f32> {
    // The 20-direction R2 sequence used in begin.csh.
    let index = ((i * 50u + 1u) % 1000u) * 20u + i;
    let xi = fract(vec2<f32>(0.75487765, 0.56984026) * f32(index)) * vec2<f32>(1.0, 0.9);
    let planar = sqrt(1.0 - xi.x * xi.y);
    let angle = TAU * xi.y;
    let ray = unit(vec3<f32>(cos(angle) * planar, xi.x, sin(angle) * planar));
    // The mapping in skyFromTex uses only atan(x,z) and asin(y).
    let y = ray.y * 0.5 + 0.5;
    let xz = ray.xz * sqrt(max(0.0, 1.0 - y * y) / max(1e-7, dot(ray.xz, ray.xz)));
    return vec3<f32>(xz.x, y, xz.y);
}

// Until the panorama is ready, the fallback probe contains the bright
// forward-scattering rim.
// For diffuse surfaces project that lobe onto the upper hemisphere and
// retain a cool sky component as the direct beam shifts towards red.
// Water, atmospheric scattering and the clear-sky history use the full
// probe instead. Evaluate the correction only once per frame.
fn fallback_irradiance(ambient: vec3<f32>, elevation: f32) -> vec3<f32> {
    if !clouds_on {
        return ambient;
    }
    let altitude = saturate(elevation / select(1.0, 0.819152, iris_sun_path));
    let projected = altitude * altitude;
    let horizon = exp(-10.0 * projected);
    let daylight_weight = mix(vec3<f32>(0.30, 0.34, 0.45), vec3<f32>(1.0), projected)
        + vec3<f32>(0.28, 0.48, 0.67) * horizon;
    let weight = mix(vec3<f32>(0.49), daylight_weight, smoothstep(-0.10, 0.19, elevation));
    return ambient * mix(weight, vec3<f32>(1.0), frame.rain);
}

// Only sample a complete panorama from the previous frame. Its first
// texel stores a signed world-clock stamp. Ignore flashes here because
// the terrain and volume passes add their energy separately.
fn sky_probe_available() -> bool {
    if frame.reset_reasons != 0u || frame.delta_time <= 0.0 || frame.delta_time >= 0.13
        || dot(frame.camera_motion, frame.camera_motion) >= 64.0 {
        return false;
    }
    let previous = textureLoad(cloud_view_previous, vec2<i32>(0, 544), 0).a;
    let tick = round(eclipse_cloud_wind() * 20.0) % 2039.0 + 1.0;
    let delta = tick - previous;
    return previous > 0.0 && abs(delta - 2039.0 * round(delta / 2039.0)) <= 5.0;
}

// Eclipse uses smooth(..., 100, 100) for puddles and (100, 400)
// for snow. The time unit is a tenth of a second. Positive values
// represent rain, negative ones snow. Use two half-float channels so
// a single frame's change does not round away at high frame rates.
fn surface_weather(residual: f32, previous: f32) -> vec2<f32> {
    var goal = 0.0;
    if frame.rain > 0.01 {
        if frame.precipitation == 1u {
            goal = 1.0;
        } else if frame.precipitation == 2u && snow_overlay {
            goal = -1.0;
        }
    }
    var amount = goal;
    // A cleared resource or a probe from another dimension has no residual.
    if residual <= -1.0 {
        let value = previous + (-1.0 - residual) / 1024.0;
        let initial = select(value, 0.0, value * goal < 0.0);
        let half_life = select(10.0, 40.0, initial < 0.0 && goal == 0.0);
        amount = mix(goal, initial, exp2(-max(0.0, frame.delta_time) / half_life));
    }
    let scaled = amount * 1024.0;
    return vec2<f32>(floor(scaled) / 1024.0, -1.0 - fract(scaled));
}

fn store_light_probes() {
    let sun = eclipse_sun_direction();
    let orbit = eclipse_orbit(eclipse_mode);
    let sun_color = solar_probe(sun);
    let ground = eclipse_atmosphere(-UP, orbit);
    let history = textureLoad(lightning_state_previous, vec2<i32>(1, 0), 0);
    let previous = textureLoad(lightning_state_previous, vec2<i32>(5, 0), 0);
    let panorama = sky_probe_available() && history.a <= -1.0;
    var clear_sum = vec3<f32>(0.0);
    var cloudy_sum = vec3<f32>(0.0);
    for (var i = 0u; i < 20u; i++) {
        let ray = hemisphere_ray(i);
        let air = eclipse_atmosphere(ray, orbit);
        clear_sum += air;
        if panorama {
            // begin.csh samples the 20 R2 directions from prepare4 before
            // it renders the next sky. The panorama includes the air column.
            cloudy_sum += textureSampleLevel(cloud_view_previous, linear_sampler, cloud_probe_uv(ray), 0.0).rgb;
        } else {
            let clouds = eclipse_cloud_reflection(frame.camera_position, ray, orbit);
            cloudy_sum += air * (1.0 - clouds.a) + clouds.rgb;
        }
    }
    let sky = clear_sum * 0.05;
    let cloudy = cloudy_sum * 0.05;
    let storm_tint = mix(vec3<f32>(0.7, 0.7, 0.6), vec3<f32>(0.4, 0.4, 0.3), frame.thunder);
    let tint = mix(vec3<f32>(1.0), storm_tint, frame.rain);
    // The atlas uses /1200. Undo the /150 convention before Eclipse's
    // luminance compression, then store /900 for diffuse materials.
    var ambient = (4.0 / 3.0) * cloudy * tint / (1.0 + 1.6 * dot(cloudy, LUMA));
    var diffuse = ambient;
    if panorama {
        diffuse = mix(previous.rgb, ambient, 0.06);
        ambient = mix(history.rgb, ambient, 0.06);
    } else {
        diffuse = fallback_irradiance(ambient, sun.y);
    }
    let weather = surface_weather(history.a, previous.a);
    textureStore(lightning_state, vec2<i32>(1, 0), vec4<f32>(ambient, weather.y));
    textureStore(lightning_state, vec2<i32>(2, 0), vec4<f32>(sun_color, 1.0));
    textureStore(lightning_state, vec2<i32>(3, 0), vec4<f32>(ground * tint, 1.0));
    textureStore(lightning_state, vec2<i32>(4, 0), vec4<f32>(min(sky, vec3<f32>(2.0)), sun.y + 2.0));
    textureStore(lightning_state, vec2<i32>(5, 0), vec4<f32>(diffuse, weather.x));
}

fn store_nether_probes() {
    // Eclipse samples the low mips of its 256-block volumetric sky along
    // the normal. Compress that sky into three elevation bands. Only the
    // probe pass needs to integrate these rays, regardless of terrain area.
    let limit = min(frame.render_distance, 192.0);
    let blend = 1.0 - exp(-max(frame.delta_time, 0.001) * 9.0);
    let turn = f32(frame.frame_index % 16u) * (TAU / 128.0);
    for (var band = 1; band <= 3; band++) {
        let elevation = f32(2 - band);
        var sum = vec3<f32>(0.0);
        for (var i = 0u; i < 8u; i++) {
            let angle = turn + f32(i) * (TAU / 8.0);
            let latitude = elevation * 0.92 + (f32((i * 3u) & 7u) - 3.5) * 0.02;
            let radius = sqrt(1.0 - latitude * latitude);
            let ray = vec3<f32>(cos(angle) * radius, latitude, sin(angle) * radius);
            sum += nether_fog_along(ray, limit, 0.0).rgb;
        }
        let coord = vec2<i32>(band, 0);
        let history = textureLoad(lightning_state_previous, coord, 0);
        let radiance = mix(history.rgb, sum * 0.125, select(1.0, blend, history.a == 1.5));
        textureStore(lightning_state, coord, vec4<f32>(radiance, 1.5));
    }
    textureStore(lightning_state, vec2<i32>(4, 0), vec4<f32>(0.0));
    textureStore(lightning_state, vec2<i32>(5, 0), vec4<f32>(0.0));
}

fn compute(input: ComputeInput) {
    if !input.in_bounds {
        return;
    }
    let cell = vec2<i32>(0);
    let history = textureLoad(lightning_state_previous, cell, 0);
    if frame.dimension == 0 {
        store_light_probes();
    } else if frame.dimension == -1 {
        store_nether_probes();
    } else {
        for (var i = 1; i <= 5; i++) {
            textureStore(lightning_state, vec2<i32>(i, 0), vec4<f32>(0.0));
        }
    }
    if frame.dimension == 1 {
        // The End has its own shader-driven flashes, separate from vanilla lightning.
        if history.a != 0.375 {
            textureStore(lightning_state, cell, vec4<f32>(0.0, 0.5, hash21(frame.camera_position.xz), 0.375));
            return;
        }
        let dt = frame.delta_time;
        var timer = history.g - dt;
        var seed = history.b;
        var pulse = 0.0;
        if timer <= 0.0 {
            let event = vec2<f32>(f32(frame.frame_index % 65521u), seed * 401.0);
            let wait = hash21(event);
            timer = wait * wait * wait * wait * wait * 5.0;
            seed = hash21(event + 17.62);
            pulse = 1.0;
        }
        let glow = mix(history.r, pulse, saturate(4.0 * dt));
        textureStore(lightning_state, cell, vec4<f32>(glow, timer, seed, 0.375));
        return;
    }
    // Frame sky_color is decoded by Horizon. Its flash is applied before that decode.
    let sky = pow(max(frame.sky_color, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.2));
    if frame.dimension != 0 || history.a < 0.1 || history.a == 0.375 {
        textureStore(lightning_state, cell, vec4<f32>(sky, 0.25));
        return;
    }

    // ClientLevel changes the sky by exactly 22% of the distance to this RGB
    // during a flash. Comparing that signature across frames avoids triggering
    // on every thunderstorm or assuming a position for the lightning bolt.
    let flash_tint = vec3<f32>(0.8, 0.8, 1.0);
    let expected = 0.22 * (flash_tint - history.rgb);
    let residual = length((sky - history.rgb) - expected);
    let was_flashing = history.a > 0.5;
    let tolerance = select(0.0105, 0.043, was_flashing);
    if length(expected) > 0.031 && residual < tolerance {
        let inferred_base = clamp((sky - 0.22 * flash_tint) / 0.78, vec3<f32>(0.0), vec3<f32>(1.0));
        let base = mix(history.rgb, inferred_base, select(0.0, 0.31, was_flashing));
        textureStore(lightning_state, cell, vec4<f32>(base, 1.0));
    } else {
        textureStore(lightning_state, cell, vec4<f32>(sky, 0.25));
    }
}
