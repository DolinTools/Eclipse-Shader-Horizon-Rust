fn weather(input: WeatherInput) -> vec4<f32> {
    let orbit = eclipse_orbit(eclipse_mode);
    let ray = unit(input.position);
    let sun = daylight() * solar_visibility(orbit);
    let facing = saturate(dot(ray, eclipse_sun_direction()));
    let scatter = 0.21 + 0.79 * facing * facing * facing;
    let sky = input.light.y * input.light.y;
    let lamp = vec3<f32>(0.65, 0.30, 0.11) * input.light.x * input.light.x * input.light.x;
    let ice_blue = vec3<f32>(0.42, 0.60, 0.82);
    let storm = frame.thunder * 0.75 + frame.rain * 0.25;
    let fog = 1.0 - exp(-length(input.position) * (0.021 + storm * 0.029));
    if input.snow {
        let fill = vec3<f32>(0.12, 0.20, 0.32) * sky;
        let light = fill + solar_color() * sun * scatter * sky + lamp + vec3<f32>(0.06);
        let color = mix(input.color.rgb * light, frame.fog_color, fog * 0.51);
        return vec4<f32>(color, input.color.a * 0.83 * (1.0 - fog * 0.45));
    }
    let dusk_tint = mix(ice_blue, vec3<f32>(0.48, 0.57, 0.70), storm);
    let sun_spec = solar_color() * sun * scatter * sky * 0.58;
    let light = dusk_tint * (0.12 + 0.20 * sky) + sun_spec + lamp;
    let color = mix(input.color.rgb * light, frame.fog_color, fog * 0.53);
    return vec4<f32>(color, input.color.a * (0.29 + storm * 0.15) * (1.0 - fog * 0.62));
}
