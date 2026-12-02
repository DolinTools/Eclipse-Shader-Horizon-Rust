const WATER_VOLUME_RANGE = 32.0;
const WATER_GUESSED_DEPTH = 1.35;
// cos(asin(1 / 1.333)), averaged over waves not represented in the depth buffer.
const WATER_SKY_CRITICAL_COSINE = 0.661;

struct WaterVolumePath {
    ray: vec3<f32>,
    distance: f32,
    source_depth: f32,
}

fn water_volume_path(uv: vec2<f32>, depth: f32) -> WaterVolumePath {
    let far_position = view_position(uv, max(0.0001, depth));
    let direction = unit(far_position);
    var distance = min(length(far_position), WATER_VOLUME_RANGE);
    if depth <= 0.0 {
        // Scene depth includes drawn water. The engine supplies no mirror plane underwater,
        // so only rays missing the mesh need an estimate of where they would leave the water.
        let width = 0.08 + 0.025 * min(water_wave_strength, 2.0);
        let sky = smoothstep(WATER_SKY_CRITICAL_COSINE - width, WATER_SKY_CRITICAL_COSINE + width, direction.y);
        let exit_distance = WATER_GUESSED_DEPTH / max(direction.y, 0.20);
        distance = mix(distance, min(distance, exit_distance), sky);
    }
    return WaterVolumePath(direction, distance, WATER_GUESSED_DEPTH);
}
