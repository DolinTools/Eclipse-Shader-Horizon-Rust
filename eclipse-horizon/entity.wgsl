fn entity(input: EntityInput) -> Surface {
    var base = input.albedo.rgb * input.tint.rgb;
    if input.overlay.a > 0.0 {
        let gamma = vec3<f32>(1.0 / 2.2);
        let overlay = mix(pow(base, gamma), pow(input.overlay.rgb, gamma), pow(input.overlay.a, 0.8));
        base = pow(overlay, vec3<f32>(2.2));
    }
    let tint = eclipse_albedo(base);
    let orbit = eclipse_orbit(eclipse_mode);
    let sun = eclipse_sun_direction();
    let direction = select(orbit.moon, sun, sun.y > 0.0);
    var source = vec3<f32>(0.0);
    if dot(input.normal, direction) > 0.0 {
        source = eclipse_ground_source(input.position, input.light.y, orbit, direction);
    }
    let shadow = eclipse_world_shadow(input.position, input.normal, input.light.y, direction, source, 0.0);
    let light = scene_light(input.position, input.normal, input.light, false, input.lightmap,
        input.colored_light, 0.0, tint, direction, shadow, source, eclipse_surface_probe().rgb);
    let tier = f32(input.light_source_tier);
    let glow = tier * (0.18 + 0.071 * tier);
    // The shared diffuse model already shades using the face normal.
    // Applying vanilla's directional shade as well would darken faces twice.
    let color = tint * (light.color + glow);
    return Surface(vec4<f32>(scene_fog(color, input.position, orbit), input.albedo.a * input.tint.a));
}
