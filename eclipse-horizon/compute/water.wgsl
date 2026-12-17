// The four channels hold height, vertical speed and both slopes. The corner
// outside the circular domain keeps the last surface level in .b. The sign
// of .a indicates immersion (+), a known level above water (-), or no level
// (0). Its magnitude over one is the time left until the wake is at rest.
// Its .rg are always zero for the wave stencil.
fn previous_wave(cell: vec2<i32>) -> vec2<f32> {
    if any(cell < vec2<i32>(0)) || any(cell >= WAVE_SIZE) {
        return vec2<f32>(0.0);
    }
    return textureLoad(wave_state_previous, cell, 0).rg;
}

fn water_entry_from_shadow() -> f32 {
    // Only the metadata cell calls this, and only when the entry height
    // was lost. Compare the eye with the first water caster on its light
    // ray. A low sun or opaque roof cannot provide a local measurement.
    let elevation = frame.light_direction.y;
    if frame.has_shadow == 0u || elevation < 0.28 {
        return -1.0;
    }
    let origin = shadow_position(vec3<f32>(0.0));
    if any(origin <= vec3<f32>(0.001)) || any(origin >= vec3<f32>(0.999)) {
        return -1.0;
    }
    let cell = vec2<i32>(origin.xy * vec2<f32>(textureDimensions(shadow_color)));
    let surface = textureLoad(shadow_map_translucent, cell, 0);
    if surface >= origin.z || textureLoad(shadow_map, cell, 0) <= origin.z ||
            textureLoad(shadow_color, cell, 0).a < 0.995 {
        return -1.0;
    }
    let axis = vec3<f32>(frame.shadow_view_proj[0].z, frame.shadow_view_proj[1].z, frame.shadow_view_proj[2].z);
    let depth = (origin.z - surface) * elevation / max(1e-5, abs(dot(axis, frame.light_direction)));
    return select(-1.0, depth, depth < 96.0);
}

fn water_entry_level(previous: vec2<f32>) -> vec2<f32> {
    let eye_y = frame.camera_position.y;
    if frame.eye_in != 1u {
        if frame.has_reflection == 1u && abs(frame.water_plane - eye_y) < 2.25 {
            return vec2<f32>(frame.water_plane, -1.0);
        }
        if frame.in_water > 0.001 && abs(previous.y) > 0.5 && abs(previous.x - eye_y) < 2.25 {
            return vec2<f32>(previous.x, -1.0);
        }
        return vec2<f32>(0.0);
    }
    let depth = previous.x - eye_y;
    let jumped = dot(frame.camera_motion, frame.camera_motion) > 9.0;
    // Horizon stops providing its mirror plane on immersion. Retain the entry
    // level as Eclipse does, including while looking down and diving deeper.
    if !jumped && previous.y > 0.5 && depth >= -0.03 && depth < 128.0 {
        return previous;
    }
    if !jumped && previous.y < -0.5 && depth >= -0.03 && depth < 1.0 + abs(frame.camera_motion.y) {
        return vec2<f32>(previous.x, 1.0);
    }
    let measured = water_entry_from_shadow();
    if measured > 0.0 {
        let level = eye_y + measured;
        let standing = round(level - 8.0 / 9.0) + 8.0 / 9.0;
        return vec2<f32>(select(level, standing, abs(level - standing) < 0.08 && standing >= eye_y), 1.0);
    }
    // Entering a small pool without a mirror, or loading an underwater save.
    // A source block fills 8/9 of its cell. Skylight can estimate the number
    // of intervening water blocks on a cold start in open water.
    var height = floor(eye_y) + 8.0 / 9.0;
    if height < eye_y {
        height += 1.0;
    }
    let cold_start = jumped || frame.delta_time <= 0.0 || frame.in_water >= 0.98;
    if cold_start && frame.eye_light.y > 0.33 {
        height += max(round(15.0 * (1.0 - frame.eye_light.y)) - 1.0, 0.0);
    }
    return vec2<f32>(height, 1.0);
}

fn compute(input: ComputeInput) {
    if !input.in_bounds {
        return;
    }
    let cell = vec2<i32>(input.cell.xy);
    let previous = textureLoad(wave_state_previous, vec2<i32>(0), 0).ba;
    let submerged = frame.eye_in == 1u;
    let near_surface = frame.has_reflection == 1u &&
        abs(frame.camera_position.y - frame.water_plane - 0.62) < 1.05;
    let speed = length(frame.camera_motion * vec3<f32>(1.0, 1.2, 1.0)) / max(frame.delta_time, 0.001);
    let immersion = select(1.0, 1.0 - smoothstep(0.35, 1.8, previous.x - frame.camera_position.y),
        submerged && previous.y > 0.5);
    let contact = (near_surface || submerged) && speed > 0.15 && speed < 18.0 && immersion > 0.001;
    // At four seconds the residual wake energy is below the half-precision
    // display threshold. Keep the elapsed step representable at high FPS.
    let tick = select(0.0, max(frame.delta_time, 0.002), frame.delta_time > 0.0);
    let remaining = max(0.0, abs(previous.y) - 1.0 - tick);
    let active_time = select(0.0, select(remaining, 4.0, contact), water_simulation && frame.dimension == 0);
    if all(cell == vec2<i32>(0)) {
        let entry = water_entry_level(previous);
        textureStore(wave_state, cell, vec4<f32>(0.0, 0.0, entry.x, sign(entry.y) * (1.0 + active_time)));
        return;
    }
    let local = vec2<f32>(cell) + 0.5 - vec2<f32>(WAVE_SIZE) * 0.5;
    let radius = length(local) / f32(WAVE_SIZE.x);
    if active_time <= 0.0 || radius >= 0.49 {
        textureStore(wave_state, cell, vec4<f32>(0.0));
        return;
    }

    // Rebase on whole cells. A swim across a cell boundary transports the
    // stored field without repeatedly blurring it by fractional resampling.
    let here = frame.camera_position.xz;
    let motion = frame.camera_motion.xz;
    let anchor = wave_anchor(here);
    let shift = vec2<i32>(round((anchor - wave_anchor(here - motion)) / WAVE_CELL));
    let read_cell = cell + shift;
    let state = previous_wave(read_cell);
    let left = previous_wave(read_cell - vec2<i32>(1, 0)).x;
    let right = previous_wave(read_cell + vec2<i32>(1, 0)).x;
    let back = previous_wave(read_cell - vec2<i32>(0, 1)).x;
    let front = previous_wave(read_cell + vec2<i32>(0, 1)).x;
    let gradient = vec2<f32>(right - left, front - back) / (2.0 * WAVE_CELL);
    let laplacian = (left + right + back + front - 4.0 * state.x) / (WAVE_CELL * WAVE_CELL);

    // A restoring spring and an absorbing annulus reproduce the two pressure
    // updates in prepare1/2 with frame-rate independent damping. The Courant
    // ratio stays below 1/sqrt(2) even on frames slower than 24 Hz.
    // Two updates at 60 Hz, half a cell per update at 40 cells per block.
    let wave_speed = 1.5;
    let dt = min(frame.delta_time, min(1.0 / 24.0, 0.69 * WAVE_CELL / wave_speed));
    let edge = smoothstep(0.25, 0.49, radius);
    var velocity = state.y + (wave_speed * wave_speed * laplacian - 20.16 * state.x) * dt;
    let center = local * WAVE_CELL + (anchor - here);
    if contact && dot(center, center) < 2.25 {
        let radius_player = 0.25 + 0.25 * smoothstep(0.1, 13.0, speed);
        let offset = center + motion * 0.5;
        let r2 = dot(offset, offset) / (radius_player * radius_player + 0.04);
        // A displaced disk with a compensating rim introduces no DC bias.
        let pressure = exp(-r2) * (1.0 - r2);
        velocity += pressure * min(speed, 9.0) * dt * 2.1 * immersion;
    }
    velocity *= exp(-dt * (0.72 + 32.0 * edge));
    let height = (state.x + velocity * dt) * exp(-dt * (1.81 + 22.0 * edge));
    textureStore(wave_state, cell, vec4<f32>(clamp(height, -0.34, 0.34), clamp(velocity, -2.2, 2.2), gradient));
}
