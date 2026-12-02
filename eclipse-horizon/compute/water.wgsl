fn previous_wave(cell: vec2<i32>) -> vec2<f32> {
    if any(cell < vec2<i32>(0)) || any(cell >= WAVE_SIZE) {
        return vec2<f32>(0.0);
    }
    return textureLoad(wave_state_previous, cell, 0).rg;
}

fn compute(input: ComputeInput) {
    if !input.in_bounds {
        return;
    }
    let cell = vec2<i32>(input.cell.xy);
    if !water_simulation || frame.dimension != 0 {
        textureStore(wave_state, cell, vec4<f32>(0.0));
        return;
    }

    // One cell covers a quarter block. Rebase on whole cells so moving the window
    // preserves the existing wave without resampling it or following the player.
    let here = frame.camera_position.xz;
    let motion = frame.camera_motion.xz;
    let anchor = wave_anchor(here);
    let shift = vec2<i32>((anchor - wave_anchor(here - motion)) / WAVE_CELL);
    let read_cell = cell + shift;
    let state = previous_wave(read_cell);
    let left = previous_wave(read_cell - vec2<i32>(1, 0)).x;
    let right = previous_wave(read_cell + vec2<i32>(1, 0)).x;
    let back = previous_wave(read_cell - vec2<i32>(0, 1)).x;
    let front = previous_wave(read_cell + vec2<i32>(0, 1)).x;

    // Semi-implicit wave equation. Limit the step so c * dt / dx remains below
    // 1/sqrt(2) on a slow frame as well as one at the refresh rate.
    let dt = min(frame.delta_time, 1.0 / 24.0);
    let laplacian = (left + right + back + front - 4.0 * state.x) / (WAVE_CELL * WAVE_CELL);
    let edge = min(min(cell.x, cell.y), min(WAVE_SIZE.x - 1 - cell.x, WAVE_SIZE.y - 1 - cell.y));
    let absorption = 1.0 - smoothstep(0.0, 13.0, f32(edge));
    var velocity = (state.y + 12.25 * laplacian * dt) / (1.0 + dt * (1.05 + 22.0 * absorption));

    let center = (vec2<f32>(cell) + 0.5 - vec2<f32>(WAVE_SIZE) * 0.5) * WAVE_CELL + (anchor - here);
    let near_surface = frame.has_reflection == 1u &&
        abs(frame.camera_position.y - frame.water_plane - 0.62) < 1.05;
    let swimming = frame.eye_in == 1u || near_surface;
    let speed = length(frame.camera_motion) / max(frame.delta_time, 0.001);
    if swimming && speed > 0.18 && speed < 14.0 {
        let heading = motion / max(length(motion), 0.001);
        let nose = center + heading * 0.34;
        let radius2 = dot(nose, nose);
        if radius2 < 1.55 {
            let compression = exp(-radius2 * 6.8) * (1.0 - radius2 * 6.8);
            let vertical = abs(frame.camera_motion.y) / max(length(frame.camera_motion), 0.001);
            velocity += compression * min(speed, 7.0) * dt * (0.64 + 0.33 * vertical);
        }
    }

    let height = clamp((state.x + velocity * dt) / (1.0 + dt * (0.24 + 11.0 * absorption)), -0.34, 0.34);
    let gradient = vec2<f32>(right - left, front - back) / (2.0 * WAVE_CELL);
    textureStore(wave_state, cell, vec4<f32>(height, clamp(velocity, -2.2, 2.2), gradient));
}
