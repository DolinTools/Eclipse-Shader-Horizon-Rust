// WGSL port of Eclipse's ToneMap_AgX_minimal_merlin (color_transforms.glsl).
// The AgX approximation is from the MIT-licensed iolite implementation.
fn agx_contrast(x: vec3<f32>) -> vec3<f32> {
    let x2 = x * x;
    let x4 = x2 * x2;
    return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4
         - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}

fn white_balance(color: vec3<f32>) -> vec3<f32> {
    // BT.709 channel gains around D65 for the seven camera presets.
    var gains = array<vec3<f32>, 7>(
        vec3<f32>(0.79, 1.00, 1.41), vec3<f32>(0.88, 1.00, 1.21),
        vec3<f32>(0.94, 1.00, 1.10), vec3<f32>(1.00),
        vec3<f32>(1.07, 1.00, 0.92), vec3<f32>(1.14, 1.00, 0.86),
        vec3<f32>(1.25, 1.00, 0.77));
    return color * gains[min(white_temperature, 6u)];
}

fn agx_map(scene: vec3<f32>, curve: u32) -> vec3<f32> {
    var inset = mat3x3<f32>(
        vec3<f32>(0.8424791, 0.0423282, 0.0423757),
        vec3<f32>(0.0784336, 0.8784686, 0.0784336),
        vec3<f32>(0.0792237, 0.0791661, 0.8791430));
    var outset = mat3x3<f32>(
        vec3<f32>(1.1968790, -0.0528969, -0.0529716),
        vec3<f32>(-0.0980209, 1.1519031, -0.0980435),
        vec3<f32>(-0.0990297, -0.0989612, 1.1510737));
    var lift = 11.47393;
    var range = 14.7;
    if curve != 0u {
        lift = 12.47393;
        range = 16.5;
    }
    if curve == 2u {
        inset = mat3x3<f32>(
            vec3<f32>(0.8566272, 0.1373190, 0.1118982),
            vec3<f32>(0.0951212, 0.7612420, 0.0767994),
            vec3<f32>(0.0482516, 0.1014390, 0.8113024));
        outset = mat3x3<f32>(
            vec3<f32>(1.1271006, -0.1413298, -0.1413298),
            vec3<f32>(-0.1106066, 1.1578237, -0.1106066),
            vec3<f32>(-0.0164939, -0.0164939, 1.2519364));
    }
    let log_color = log2(max(inset * scene, vec3<f32>(1e-6)));
    let encoded = clamp((log_color + lift) / range, vec3<f32>(0.0), vec3<f32>(1.0));
    let shaped = agx_contrast(encoded);
    let gray = vec3<f32>(dot(shaped, LUMA));
    let graded = outset * (gray + (shaped - gray) * (1.25 * color_saturation));
    return pow(max(graded, vec3<f32>(0.0)), vec3<f32>(2.2));
}

fn hejl(x: vec3<f32>) -> vec3<f32> {
    let white = (3.0 * 5.30 + 0.004) / (3.0 * 5.85 + 0.0491) - 0.0814664;
    let z = x * 0.85;
    let a = 1.75 * z + 0.05;
    return ((z * a + 0.004) / (z * (a + 0.55) + 0.0491) - 0.0814664) / white;
}

fn hable(x: vec3<f32>) -> vec3<f32> {
    let white = (11.0 * (0.6 * 11.0 + 0.05) + 0.005) / (11.0 * (0.6 * 11.0 + 0.5) + 0.15) - 1.0 / 30.0;
    let z = x * 2.0;
    return ((z * (0.6 * z + 0.05) + 0.005) / (z * (0.6 * z + 0.5) + 0.15) - 1.0 / 30.0) / white;
}

fn lottes(x: vec3<f32>) -> vec3<f32> {
    let hdr_power = pow(8.0, 1.6);
    let mid_power = pow(0.23, 1.6);
    let hdr_roll = pow(8.0, 1.6 * 0.977);
    let mid_roll = pow(0.23, 1.6 * 0.977);
    let denominator = (hdr_roll - mid_roll) * 0.267;
    let a = (-mid_power + hdr_power * 0.267) / denominator;
    let b = (hdr_roll * mid_power - hdr_power * mid_roll * 0.267) / denominator;
    return pow(x, vec3<f32>(1.6)) / (a * pow(x, vec3<f32>(1.6 * 0.977)) + b);
}

fn map_curve(scene: vec3<f32>) -> vec3<f32> {
    if tone_curve <= 2u {
        return agx_map(scene, tone_curve);
    }
    let gray = vec3<f32>(dot(scene, LUMA));
    let x = max(vec3<f32>(0.0), mix(gray, scene, color_saturation));
    switch tone_curve {
        case 3u { return hejl(x); }
        case 4u {
            let color = pow(x, vec3<f32>(1.3));
            return color / (0.333 + color);
        }
        case 5u {
            let knee = 0.12 + (1.0 - 0.12) * 0.22;
            let shoulder = 1.0 - (1.0 - knee) / (1.0 + max(x - knee, vec3<f32>(0.0)) / (1.0 - knee));
            return select(x, shoulder, x >= vec3<f32>(knee));
        }
        case 6u { return hable(x); }
        case 7u {
            let color = pow(x, vec3<f32>(1.2));
            return color * (1.0 + 0.01 * color) / (0.333 + color);
        }
        case 8u { return x * (1.0 + 0.01 * x) / (0.5 + x); }
        case 9u { return 1.66 * x / (1.0 + 1.66 * x); }
        case 10u { return lottes(x); }
        case 11u {
            let color = x * 0.9;
            return color * (2.51 * color + 0.03) / (color * (2.43 * color + 0.95) + 0.12);
        }
        case 12u {
            let color = x * 1.5;
            let base = color / (1.0 + dot(color, LUMA));
            let per_channel = color / (1.0 + color);
            return mix(base, per_channel, 0.8 * per_channel + 0.2);
        }
        default { return x; }
    }
}

// Iris applies the piecewise sRGB transfer after the film curve. Horizon
// encodes the result of this stage with a fixed 1/2.2 power on SDR displays.
// Compensate here so dim surfaces and the toe of AgX survive that last step.
fn display_transfer(x: vec3<f32>) -> vec3<f32> {
    let high = 1.055 * pow(x, vec3<f32>(1.0 / 2.4)) - 0.055;
    return select(high, 12.92 * x, x < vec3<f32>(0.0031308));
}

fn tonemap(input: TonemapInput) -> vec3<f32> {
    let scene = white_balance(input.color * exposure);
    var sdr = display_transfer(clamp(map_curve(scene), vec3<f32>(0.0), vec3<f32>(1.0)));
    if highlight_crosstalk != 0.0 {
        let value = dot(sdr, LUMA);
        sdr = clamp(sdr - (sdr - value) * (value * highlight_crosstalk), vec3<f32>(0.0), vec3<f32>(1.0));
    }
    let extra = max(frame.headroom - 1.0, 0.0) * (1.0 - exp(-max(dot(scene, LUMA) - 1.1, 0.0) * 0.14));
    var output_color = sdr;
    if lens_vignette > 0.0 {
        let radial = (input.uv - 0.5) * vec2<f32>(1.38, 1.10);
        output_color *= 1.0 - lens_vignette * 0.67 * smoothstep(0.06, 0.76, dot(radial, radial));
    }
    let scatter = hash21(floor(input.pixel) + vec2<f32>(f32(frame.frame_index % 127u) * 0.725, 5.1)) - 0.5;
    let midtones = saturate(dot(sdr, LUMA));
    let noise = scatter * (1.0 / 255.0 + film_grain * 0.035 * midtones * (1.0 - 0.66 * midtones));
    let encoded = clamp(output_color + noise, vec3<f32>(0.0), vec3<f32>(1.0));
    return pow(encoded, vec3<f32>(2.2)) * (1.0 + extra);
}
