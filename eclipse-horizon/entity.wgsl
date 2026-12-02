fn entity(input: EntityInput) -> Surface {
    let base = input.albedo.rgb * input.tint.rgb;
    let orbit = eclipse_orbit(eclipse_mode);
    let shadow = eclipse_world_shadow(input.position, input.normal, input.normal, input.light.y, 0.0, orbit);
    var sun = vec3<f32>(0.0);
    if dot(input.normal, frame.sun_direction) > 0.0 {
        sun = eclipse_ground_sun(input.position, input.light.y, orbit);
    }
    let light = scene_light(input.position, input.normal, input.light, false, input.lightmap, input.colored_light, 0.0, orbit, shadow, sun);
    let shade = mix(0.65, 1.0, input.shade);
    let tint = mix(base, input.overlay.rgb, input.overlay.a);
    let tier = f32(input.light_source_tier);
    let glow = tier * (0.18 + 0.071 * tier);
    let color = tint * light * shade + base * glow;
    return Surface(vec4<f32>(scene_fog(color, input.position, orbit), input.albedo.a * input.tint.a));
}
