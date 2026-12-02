fn eclipse_relief_uv(uv: vec2<f32>, view: vec3<f32>, height: f32, fade: f32) -> vec2<f32> {
    // Forward marching with a linear refinement at the two samples around the intersection.
    let shift = view.xy * (0.057 * fade / max(view.z, 0.31));
    let layers = 8.0;
    let step_depth = 1.0 / layers;
    let delta = shift * step_depth;
    var here = uv;
    var depth = 0.0;
    var surface = 1.0 - height;
    for (var i = 0; i < 8; i += 1) {
        if depth >= surface {
            break;
        }
        let gap_before = surface - depth;
        let next = here - delta;
        if any(next < vec2<f32>(0.003)) || any(next > vec2<f32>(0.997)) {
            return here;
        }
        depth += step_depth;
        surface = 1.0 - block_normal_map(next).a;
        here = next;
        if depth >= surface {
            let fraction = gap_before / max(gap_before + depth - surface, 1e-5);
            return next + delta * (1.0 - saturate(fraction));
        }
    }
    return here;
}

const ECLIPSE_METAL_F0 = array<vec3<f32>, 8>(
    vec3<f32>(0.56, 0.57, 0.58), vec3<f32>(1.00, 0.76, 0.34),
    vec3<f32>(0.91, 0.92, 0.92), vec3<f32>(0.55, 0.55, 0.55),
    vec3<f32>(0.96, 0.64, 0.54), vec3<f32>(0.63, 0.63, 0.64),
    vec3<f32>(0.67, 0.64, 0.59), vec3<f32>(0.97, 0.96, 0.91));

fn eclipse_specular_f0(encoded: f32, albedo: vec3<f32>) -> vec3<f32> {
    let id = u32(round(encoded * 255.0));
    if id < 230u {
        return vec3<f32>(max(0.024, encoded));
    }
    if id < 238u {
        return ECLIPSE_METAL_F0[id - 230u];
    }
    return clamp(albedo, vec3<f32>(0.03), vec3<f32>(0.96));
}

fn eclipse_ggx(normal: vec3<f32>, view: vec3<f32>, light: vec3<f32>, roughness: f32, f0: vec3<f32>) -> vec3<f32> {
    let nl = saturate(dot(normal, light));
    if nl < 0.001 {
        return vec3<f32>(0.0);
    }
    let halfway = unit(light + view);
    let nv = max(0.025, dot(normal, view));
    let nh = saturate(dot(normal, halfway));
    let vh = saturate(dot(view, halfway));
    let alpha2 = max(0.00016, roughness * roughness * roughness * roughness);
    let denom = 1.0 + nh * nh * (alpha2 - 1.0);
    let distribution = alpha2 / (PI * denom * denom);
    let mask = 0.5 / max(0.001, nl * sqrt(nv * nv * (1.0 - alpha2) + alpha2)
        + nv * sqrt(nl * nl * (1.0 - alpha2) + alpha2));
    let crest = 1.0 - vh;
    let fresnel = f0 + (1.0 - f0) * crest * crest * crest * crest * crest;
    return min(fresnel * distribution * mask * nl, vec3<f32>(3.4));
}

fn material(input: MaterialInput) -> Surface {
    if input.fluid == 1u && input.translucent {
        return water_surface(input);
    }
    if input.translucent && (input.tags & 1u) != 0u {
        return glass_surface(input);
    }
    var texel = input.albedo.rgb;
    var normal = input.normal;
    var pbr = vec4<f32>(0.0);
    var occlusion = input.ao;
    let foliage = (input.material >= 1u && input.material <= 4u) || input.material == 6u;
    let view = unit(-input.position);
    let has_pbr = block_pbr_maps();
    if has_pbr && input.fluid == 0u {
        let bitangent = cross(input.normal, input.tangent.xyz) * input.tangent.w;
        var uv = input.uv;
        var data = block_normal_map(uv);
        if !foliage && !input.translucent && input.albedo.a > 0.996 && data.a < 0.999 {
            let distance = length(input.position);
            let fade = (1.0 - smoothstep(11.0, 25.0, distance)) * (1.0 - saturate(input.displaced));
            if fade > 0.016 {
                let tangent_view = vec3<f32>(dot(view, input.tangent.xyz), dot(view, bitangent), dot(view, normal));
                let relief_uv = eclipse_relief_uv(uv, tangent_view, data.a, fade);
                if any(relief_uv != uv) {
                    uv = relief_uv;
                    texel = block_texture(uv).rgb;
                    data = block_normal_map(uv);
                }
            }
        }
        let nxy = data.rg * 2.0 - 1.0;
        let nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
        let detail_normal = unit(input.tangent.xyz * nxy.x + bitangent * nxy.y + input.normal * nz);
        if dot(detail_normal, detail_normal) > 0.01 {
            normal = detail_normal;
        }
        pbr = block_specular_map(uv);
        occlusion *= data.b;
    }

    var albedo = texel * input.tint.rgb;
    let world = input.position + frame.camera_position;
    let outdoors = smoothstep(0.55, 0.96, input.light.y);
    let cold = 1.0 - smoothstep(0.06, 0.19, frame.temperature);
    var snow_cover = 0.0;
    if snow_overlay && frame.dimension == 0 && frame.precipitation == 2u && input.fluid == 0u && !input.translucent {
        let grain = hash21(floor(world.xz * 10.0));
        let blanket = hash21(floor(world.xz * 0.59));
        let snow = cold * outdoors * smoothstep(0.23, 0.94, input.normal.y) * smoothstep(0.10, 0.68, frame.wetness);
        snow_cover = smoothstep(0.17, 0.86, snow * (0.66 + 0.34 * blanket) - grain * 0.15);
        let fresh = vec3<f32>(0.70, 0.79, 0.87) * (0.82 + 0.18 * grain);
        albedo = mix(albedo, fresh, snow_cover);
        normal = unit(mix(normal, input.normal, snow_cover * 0.65));
    }

    let wet = select(0.0, frame.wetness * outdoors * (1.0 - cold) * (1.0 - snow_cover),
        frame.dimension == 0 && input.fluid == 0u && !input.translucent);
    var puddle = 0.0;
    if wet > 0.04 && input.normal.y > 0.15 && !foliage {
        let noise = textureSampleLevel(cloud_noise, cloud_noise_sampler, world.xz * 0.0092, 0.0).r;
        let dry_pore = select(0.17, saturate(pbr.b * (255.0 / 64.0)), has_pbr);
        puddle = smoothstep(0.23, 0.70, wet * (0.61 + noise * 0.67) - dry_pore * 0.28)
            * smoothstep(0.58, 0.97, input.normal.y);
    }
    albedo *= 1.0 - wet * 0.21 - puddle * 0.13;
    if puddle > 0.015 {
        let ripples = rain_rings(world.xz * 1.55, frame.time) * frame.rain * puddle;
        let puddle_normal = unit(input.normal + vec3<f32>(ripples * 0.077, 0.0, -ripples * 0.053));
        normal = unit(mix(normal, puddle_normal, puddle * 0.91));
    }

    let lab_sss = saturate((pbr.b * 255.0 - 64.0) / 191.0);
    let subsurface = max(lab_sss, select(0.0, 0.72, foliage)) * (1.0 - snow_cover);
    let smoothness = saturate(max(pbr.r, 0.94 * puddle + 0.22 * wet * (1.0 - puddle)) * (1.0 - snow_cover * 0.90));
    let is_metal = pbr.g >= 229.5 / 255.0;
    let orbit = eclipse_orbit(eclipse_mode);
    let shadow = eclipse_world_shadow(input.position, input.normal, normal, input.light.y, subsurface, orbit);
    var sun = vec3<f32>(0.0);
    if subsurface > 0.0 || dot(normal, frame.sun_direction) > 0.0 {
        sun = eclipse_ground_sun(input.position, input.light.y, orbit);
    }
    let plant = foliage && input.material != 1u;
    let lighting = scene_light(input.position, normal, input.light, plant, input.lightmap, input.colored_light, subsurface, orbit, shadow, sun);
    var color = albedo * lighting * mix(0.35, 1.0, occlusion) * select(1.0, 0.29, is_metal);

    if smoothness > 0.03 || is_metal {
        let reflection = reflect(-view, normal);
        let f0 = mix(eclipse_specular_f0(pbr.g, albedo), vec3<f32>(0.019), puddle * 0.65);
        let roughness = max(0.15, 1.0 - smoothness);
        let edge = 1.0 - saturate(dot(view, normal));
        let fresnel = f0 + (1.0 - f0) * edge * edge * edge * edge * edge;
        if frame.dimension == 0 {
            let highlight = eclipse_ggx(normal, view, frame.sun_direction, roughness, f0);
            let ambient_reflection = overworld_air(reflection, orbit) * fresnel * (0.16 + smoothness * 0.55) * outdoors;
            color += ambient_reflection + sun * highlight * outdoors * shadow.strength * shadow.transmission;
        } else if frame.dimension == 1 {
            let direction = unit(END_LIGHT - world);
            let key = eclipse_end_key(input.position, direction);
            color += end_air(reflection) * fresnel * smoothness + key * eclipse_ggx(normal, view, direction, roughness, f0);
        }
    }

    let pbr_emission = select(0.0, pbr.a * 3.25, pbr.a > 0.0 && pbr.a < 0.997);
    var emission = pbr_emission;
    if input.material == 5u && glowing_ores {
        let peak = max(texel.r, max(texel.g, texel.b));
        let trough = min(texel.r, min(texel.g, texel.b));
        let saturation = 1.0 - pow(saturate(trough / max(peak, 0.0001)), 1.0 / 2.2);
        let ore = smoothstep(0.05, 0.15, saturation) * pow(peak, 3.5 / 2.2) * 1.16;
        emission = max(emission, ore);
    }
    if input.emission > 0.0 || input.light_source_tier > 0u {
        let brightest = 0.5 * (dot(texel, LUMA) + max(texel.r, max(texel.g, texel.b)));
        let threshold = select(0.27, input.light_source_threshold, input.light_source_threshold > 0.003);
        let emissive_texel = select(smoothstep(threshold * 0.52, min(1.0, threshold * 1.33), brightest), 1.0,
            input.light_source_whole);
        let tier = f32(input.light_source_tier);
        let rgb_emission = emissive_texel * max(input.emission * input.emission * 0.97, tier * (0.24 + 0.082 * tier));
        emission = max(emission, rgb_emission);
    }
    emission *= 1.0 - snow_cover * 0.55;
    color += albedo * emission;
    if !input.translucent {
        set_surface(normal, smoothness, emission);
    }
    return Surface(vec4<f32>(scene_fog(color, input.position, orbit), input.albedo.a));
}
