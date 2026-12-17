const WATER_VOLUME_RANGE = 32.0;
const WATER_FOG_RANGE = 112.0;

struct WaterVolumePath {
    ray: vec3<f32>,
    distance: f32,
    source_depth: f32,
}

fn water_volume_path(uv: vec2<f32>, depth: f32) -> WaterVolumePath {
    let far_position = view_position(uv, max(0.00001, depth));
    let direction = unit(far_position);
    let entry = textureLoad(wave_state, vec2<i32>(0), 0).ba;
    let source_depth = select(1.0, max(0.025, entry.x - frame.camera_position.y), entry.y > 0.5);
    // Only the scattered-light integral stops at 32 blocks. Extinction still
    // follows the full distance, so distant geometry cannot glow through a lake.
    var distance = min(length(far_position), WATER_FOG_RANGE);
    if depth <= 0.0 {
        // Only rays missing a surface need an estimate. The normal mesh writes
        // its depth and already includes the animated Snell window.
        let exit_distance = source_depth / max(direction.y, 0.08);
        let sky = smoothstep(0.43, 0.61, direction.y);
        distance = mix(distance, min(distance, exit_distance), sky);
    }
    return WaterVolumePath(direction, distance, source_depth);
}

fn water_bloom_clarity(uv: vec2<f32>, depth: f32) -> f32 {
    if frame.eye_in != 1u || max(frame.blindness, frame.darkness) > 0.1 {
        return 1.0;
    }
    // The client discards alpha on ordinary post outputs. Evaluate Eclipse's
    // composite4 mean transmission in the lens pass that consumes it.
    let path = water_volume_path(uv, depth);
    let transmission = exp(-WATER_ABSORPTION * path.distance);
    return mix(1.0, 0.25 + dot(transmission, vec3<f32>(0.25)), 0.55 + 0.45 * frame.in_water);
}
