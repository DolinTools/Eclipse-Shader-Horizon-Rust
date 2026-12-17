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

// LabPBR hardcoded conductors, in index order 230 to 237.
const ECLIPSE_METAL_F0 = array<vec3<f32>, 8>(
    vec3<f32>(0.53122883, 0.51235724, 0.49582855), vec3<f32>(0.94422997, 0.77610212, 0.37340200),
    vec3<f32>(0.91229803, 0.91385063, 0.91968058), vec3<f32>(0.55559682, 0.55453708, 0.55477943),
    vec3<f32>(0.92595220, 0.72090164, 0.50415424), vec3<f32>(0.63248381, 0.62593707, 0.64147890),
    vec3<f32>(0.67884923, 0.64240056, 0.58840963), vec3<f32>(0.96200000, 0.94946811, 0.92211571));

fn eclipse_reflection_visibility(f0: f32, smoothness: f32) -> f32 {
    // The threshold in specular.glsl fades rough dielectrics into their
    // diffuse response. Conductors retain the environment at any roughness.
    let dielectric = max(255.0 * f0 - 26.0, 0.0) / 229.0;
    let base = saturate((0.65 - dielectric) / 0.35);
    let sharp = saturate((smoothness - 0.30) / 0.30);
    let curve = 1.0 - max(0.0, base * saturate(10.0 * (1.0 - smoothness)) - sharp);
    let blend = 1.0 - curve * curve;
    return 1.0 - blend * blend;
}

fn eclipse_ggx(normal: vec3<f32>, view: vec3<f32>, light: vec3<f32>, linear_roughness: f32,
               reflectance: vec3<f32>, tint: vec3<f32>) -> vec3<f32> {
    let nl = saturate(dot(normal, light));
    let halfway = unit(light + view);
    let nh = saturate(dot(normal, halfway));
    let lh = saturate(dot(light, halfway));
    let r = max(0.0001, linear_roughness * linear_roughness * sqrt(linear_roughness));
    let denom = nh * nh * r + (1.0 - nh * nh);
    let distribution = r / (PI * denom * denom);
    let fresnel = mix(reflectance, vec3<f32>(1.0), exp2((-5.55473 * lh - 6.98316) * lh)) * tint;
    let visibility = max(0.0001, mix(0.25 * r, 1.0, lh * lh));
    return min(fresnel * (distribution * nl / visibility), vec3<f32>(120.0));
}

fn eclipse_material_sss(id: u32, specular_b: f32) -> f32 {
    // LabPBR values below 65 are porosity, so Eclipse falls back to the
    // block's SSS mask. The mask itself uses the same 8-bit encoding.
    var mask = specular_b;
    if specular_b < 65.0 / 255.0 {
        switch id {
            case 1u { mask = 1.0; }
            case 2u, 3u, 4u, 8u, 9u { mask = 0.5; }
            case 6u { mask = 0.65; }
            default { return 0.0; }
        }
    }
    return saturate((mask * 255.0 - 65.0) / 190.0);
}

fn eclipse_surface_light(light: SceneLight, sky_light: f32, emission: f32, reflection: vec2<f32>) -> f32 {
    // The client stores this value unfiltered. A 30-bit payload biased by
    // 0x10000000 keeps the floating-point exponent in [32, 159], avoiding
    // denormals, infinities and NaNs. Reflective materials use the sign bit.
    let scale = 1.0 / max(0.00001, dot(light.color, LUMA) + emission);
    let diffuse = scale * (1.0 - reflection.y);
    let shares = pack4x8unorm(vec4<f32>(light.direct * diffuse, light.sky * diffuse, 0.0, 0.0));
    let emissive = u32(round(saturate(emission * scale) * 15.0));
    let scatter = u32(round(saturate(light.scatter.x * diffuse) * 15.0));
    if reflection.x > 0.01 && emissive + scatter == 0u {
        // A negative value marks reflective surfaces. The upper byte then
        // holds Fresnel weight and the fraction the SSR hit can replace.
        let weight = u32(round(sqrt(saturate(reflection.x)) * 15.0));
        let replace = u32(round(saturate(reflection.y) * 15.0));
        return -bitcast<f32>(0x10000000u + (shares | (weight << 16u) | (replace << 20u)));
    }
    // The post pass needs the fraction of scatter from the sky and the
    // original skylight to apply the screen-space part of SubsurfaceScattering_sky.
    let ratio = u32(round(saturate(light.scatter.y / max(1e-6, light.scatter.x)) * 7.0));
    let level = u32(round(saturate((sky_light - 0.05) * 1.06) * 7.0));
    let mask = shares | (emissive << 16u) | (scatter << 20u) | (ratio << 24u) | (level << 27u);
    return bitcast<f32>(0x10000000u + mask);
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
    var material_ao = 1.0;
    let plant = (input.material >= 2u && input.material <= 4u) || input.material == 6u;
    let foliage = plant || input.material == 1u || input.material == 9u;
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
        material_ao = 0.5 + 0.5 * data.b;
    }

    var albedo = eclipse_albedo(texel * input.tint.rgb * material_ao);
    let world = input.position + frame.camera_position;
    let distance = length(input.position);
    let lightmap_sky = saturate((input.light.y - 0.05) * 1.06);
    let outdoors = smoothstep(0.85, 1.0, lightmap_sky);
    let is_metal = pbr.g >= 229.5 / 255.0;
    let probe = eclipse_surface_probe();
    let wetness = max(0.0, probe.a);
    let snow = max(0.0, -probe.a);
    let weather_surface = input.fluid == 0u && !input.translucent && lightmap_sky > 0.0
        && (wetness > 0.01 / 3.0 || snow > 0.01);
    var snow_cover = 0.0;
    var smoothness = pbr.r;
    let snow_uv = world.xz * 0.1;
    // The three weather maps share the same ten-block repeat. Horizon
    // samples pack PNGs at LOD 0, so blend towards their measured means
    // once the projected footprint covers several texels.
    let projected = distance / max(0.20, abs(dot(input.normal, view)));
    let grain = 1.0 - smoothstep(9.0, 42.0, projected);
    var weather_gloss = 0.94046;
    if weather_surface && outdoors > 0.0 && grain > 0.0 {
        weather_gloss = mix(weather_gloss, textureSampleLevel(snow_r, snow_r_sampler, snow_uv, 0.0).g, grain);
    }
    if weather_surface && snow_overlay && snow > 0.01 && outdoors > 0.0 && !is_metal && frame.eye_in != 1u {
        let projected_y = normal.y / max(0.001, dot(abs(normal), vec3<f32>(1.0)));
        let cutoff = select(0.72, 0.5, input.material == 6u);
        let slope = saturate(clamp(normal.y, cutoff, 1.0) - projected_y);
        let cover = saturate(outdoors - 2.0 * slope);
        let melting = 1.0 - snow;
        if cover > 0.0 {
            var snow_color = vec3<f32>(0.6162, 0.6074, 0.5881);
            var snow_normal = vec3<f32>(0.2356, 0.8379, -0.2343);
            if grain > 0.0 {
                let a = textureSampleLevel(snow_a, snow_a_sampler, snow_uv, 0.0).rgb;
                let n = textureSampleLevel(snow_n, snow_n_sampler, snow_uv, 0.0).rbg;
                snow_color = mix(snow_color, a, grain);
                snow_normal = mix(snow_normal, 2.0 * n - 1.0, grain);
            }
            snow_color = pow(snow_color, vec3<f32>(2.0 / 0.9));
            if input.material != 6u {
                snow_color = mix(vec3<f32>(0.80, 0.75, 0.85), snow_color, abs(input.normal.y));
            }
            snow_cover = smoothstep(0.1 + 0.5 * melting, 0.5 + 0.9 * melting,
                length(snow_color) * cover * snow);
            albedo = mix(albedo, 2.5 * snow_color, snow_cover);
            normal = unit(mix(normal, unit(snow_normal), snow_cover));
            smoothness = mix(smoothness, weather_gloss, sqrt(snow_cover));
        }
        let melt = smoothstep(0.15, 0.7, snow) * smoothstep(0.0, 0.2, melting) * outdoors;
        smoothness = mix(smoothness, 0.75 * weather_gloss, melt);
    }

    var puddle = 0.0;
    if weather_surface && wetness > 0.0 {
        // Eclipse puddle mode 1. Water gathers first in low spots, then
        // soaks porous material. Walls use a vertically drifting pattern.
        let wet = wetness * 3.0;
        let half_wet = min(wet, 1.0);
        let full_wet = saturate(wet - 2.0);
        let drift = vec2<f32>(0.0, frame.time * 0.05);
        let wall_scale = vec2<f32>(2.0, 0.5);
        var uv = mix(world.xz, world.xy * wall_scale + drift, abs(input.normal.z));
        uv = mix(uv, world.zy * wall_scale + drift, abs(input.normal.x));
        if input.material == 6u {
            uv = world.xz;
        }
        let noise = water_noise(uv * 0.02);
        let low = max(half_wet - noise, 0.0);
        let low2 = low * low;
        let pooled = saturate(half_wet - exp(-25.0 * low2 * low2 * low));
        let porosity = select(0.0, pbr.b * (255.0 / 64.5), pbr.b <= 64.5 / 255.0);
        // Moisture darkens sheltered faces too. Only the reflective film
        // requires direct exposure to the sky.
        let darkening = max(pooled, 0.5 * full_wet * (1.0 + porosity)) * lightmap_sky;
        puddle = max(pooled, full_wet) * lightmap_sky * outdoors;
        if !is_metal && darkening > 0.001 {
            albedo = pow(albedo * (1.0 - 0.08 * darkening), vec3<f32>(1.0 + 0.7 * darkening));
        }
        if puddle > 0.001 {
            var wet_normal = input.normal;
            if input.normal.y > 0.04 && !foliage && distance < 35.0 && frame.rain > 0.01 {
                let rings = water_rain_normal(1.2 * world.xz).xzy;
                let amplitude = (1.0 - smoothstep(10.0, 35.0, distance)) * frame.rain;
                wet_normal = unit(mix(input.normal, rings, amplitude));
            }
            normal = unit(mix(normal, wet_normal, puddle * saturate(input.normal.y)));
            smoothness = mix(smoothness, 0.5 * (1.0 + weather_gloss), puddle * 0.90);
        }
    }

    let subsurface = eclipse_material_sss(input.material, pbr.b) * (1.0 - snow_cover);
    let orbit = eclipse_orbit(eclipse_mode);
    var immersion = 0.0;
    if frame.eye_in == 1u && frame.dimension == 0 {
        let entry = textureLoad(wave_state, vec2<i32>(0), 0).ba;
        immersion = select(0.0, max(0.0, entry.x - world.y), entry.y > 0.5);
    }
    let sun = eclipse_sun_direction();
    let source_dir = select(orbit.moon, sun, sun.y > 0.0);
    var source = vec3<f32>(0.0);
    if subsurface > 0.0 || dot(normal, source_dir) > 0.0 {
        source = eclipse_ground_source(input.position, input.light.y, orbit, source_dir);
    }
    let shadow = eclipse_world_shadow(input.position, input.normal, input.light.y, source_dir, source, immersion);
    let light = scene_light(input.position, normal, input.light, plant, input.lightmap, input.colored_light,
        subsurface, albedo, source_dir, shadow, source, probe.rgb);
    // The HQ path already accounts for geometric occlusion in screen space.
    // Blend vanilla AO back in as that pass fades out on distant terrain.
    let range = max(56.0, frame.render_distance * 0.62);
    let vanilla = select(1.0, smoothstep(range * 0.68, range, distance), ambient_strength > 0.0);
    let ao = mix(1.0, input.ao, 0.11 + 0.54 * vanilla);
    var color = albedo * light.color * ao;
    var reflected = vec2<f32>(0.0);

    if smoothness > 0.03 || is_metal {
        let f0 = select(pbr.g, 0.02, pbr.g == 0.0);
        let roughness = (1.0 - smoothness) * (1.0 - smoothness);
        var reflectance = vec3<f32>(f0);
        var tint = vec3<f32>(1.0);
        if is_metal {
            tint = select(albedo, sqrt(albedo), f0 >= 254.5 / 255.0);
            reflectance = select(ECLIPSE_METAL_F0[u32(clamp(f0 * 255.0 - 229.5, 0.0, 7.0))],
                tint, f0 >= 254.5 / 255.0);
        }
        var mask = saturate((lightmap_sky - 0.9) * 10.0);
        mask = 1.0 - mask * mask;
        mask = 1.0 - mask * mask;
        let diffuse = color * select(1.0, 1.0 - mask, is_metal);
        let visibility = eclipse_reflection_visibility(f0, smoothness);
        var specular = vec3<f32>(0.0);
        color = diffuse;
        if visibility > 0.0 {
            let nv = saturate(dot(view, normal));
            let curves = exp(-4.0 * pow(1.0 - roughness, 2.5));
            let brightness = exp(-3.0 * pow(smoothness, 3.5));
            let edge = pow(1.0 - pow(nv, 1.0 + 0.9 * curves), 5.0 - 2.4 * curves);
            let fresnel = mix(reflectance, vec3<f32>(1.0), edge * (1.0 - 0.935 * brightness)) * tint * visibility;
            let direction = reflect(-view, normal);
            var background = diffuse;
            if frame.dimension == 0 && mask > 0.0 {
                var sky = water_reflected_sky(direction, 1.0);
                if frame.eye_in == 1u {
                    sky *= 2.0 * exp(-WATER_ABSORPTION * 15.0);
                }
                background = mix(diffuse, sky, mask);
            } else if frame.dimension == 1 {
                background = end_air(direction);
            } else if frame.dimension == -1 {
                background = mix(diffuse, frame.fog_color, 0.50);
            }
            specular = background * fresnel;
            color = diffuse * (1.0 - fresnel);
            reflected.x = dot(fresnel, LUMA);
        }
        if frame.dimension == 0 && mask > 0.0 && dot(source, LUMA) * shadow.strength > 0.0001 {
            let highlight = eclipse_ggx(normal, view, source_dir, roughness, reflectance, tint);
            specular += source * highlight * shadow.transmission * (mask * shadow.strength * shadow.strength);
        } else if frame.dimension == 1 {
            let direction = unit(END_LIGHT - world);
            let key = eclipse_end_key(input.position, direction);
            specular += key * eclipse_ggx(normal, view, direction, roughness, reflectance, tint);
        }
        color += specular;
        reflected.y = saturate(dot(specular, LUMA) / max(0.00001, dot(color, LUMA)));
    }

    // LabPBR alpha 255 means "no emission". Only fall back to the
    // approximation for sprites with no authored emission in this texel.
    var emission = select(pbr.a, 0.0, pbr.a >= 254.5 / 255.0);
    let ore = input.material == 5u && glowing_ores;
    if pbr.a == 0.0 && (ore || input.emission > 0.0 || input.light_source_tier > 0u) {
        let peak = max(texel.r, max(texel.g, texel.b));
        let trough = min(texel.r, min(texel.g, texel.b));
        let saturation = 1.0 - pow(saturate(trough / max(peak, 0.0001)), 1.0 / 2.2);
        let chroma = smoothstep(0.05, 0.15, saturation) * pow(peak, 3.5 / 2.2);
        if ore {
            emission = 0.45 * chroma;
        } else if input.material == 10u {
            // Soul fire (block 244) uses 1.5 times Eclipse's HSV glow mask.
            emission = 0.75 * chroma;
        } else {
            let brightest = 0.5 * (dot(texel, LUMA) + peak);
            let threshold = select(0.27, input.light_source_threshold, input.light_source_threshold > 0.003);
            let core = select(smoothstep(threshold * 0.52, min(1.0, threshold * 1.33), brightest), 1.0,
                input.light_source_whole);
            let tier = f32(input.light_source_tier);
            emission = max(0.25 * chroma, core * max(input.emission * 0.35, tier * 0.16));
        }
    }
    emission *= 1.0 - snow_cover * 0.55;
    let glow = emission * emission;
    color = mix(color, 5.0 * albedo, glow);
    if !input.translucent {
        let emission_weight = 5.0 * glow / max(1.0 - glow, 0.0001);
        set_surface(normal, smoothness, eclipse_surface_light(light, input.light.y, emission_weight, reflected));
    }
    return Surface(vec4<f32>(scene_fog(color, input.position, orbit), input.albedo.a));
}
