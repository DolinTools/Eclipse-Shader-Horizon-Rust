    vec4 surfaceLightTex = data_in.lmtexcoord;
    vec4 surfaceTint = data_in.color;
    #ifdef ECLIPSE_GRASS_RAYS
    gl_FragDepth = FragCoord.z;
    if (data_in.grassBase.w > 0.0) {
        // The original UVs may be rotated or flipped. Pull the interpolants
        // back from the proxy to the actual ground plane using the triangle's
        // local coordinate derivatives, before any divergent discard.
        vec2 corner = data_in.grassCorner;
        mat2 dPlane = mat2(dFdx(corner), dFdy(corner));
        vec4 lmDx = dFdx(surfaceLightTex);
        vec4 lmDy = dFdy(surfaceLightTex);
        vec4 tintDx = dFdx(surfaceTint);
        vec4 tintDy = dFdy(surfaceTint);
        vec3 point;
        vec2 root;
        vec3 facing;
        float bladeY;
        if (!eclipseGrassHit(point, root, facing, bladeY)) discard;
        vec2 shift = inverse(dPlane) * (clamp(root, vec2(-0.4998), vec2(0.4998)) - corner);
        surfaceLightTex += lmDx * shift.x + lmDy * shift.y;
        surfaceTint = clamp(surfaceTint + tintDx * shift.x + tintDy * shift.y, 0.0, 1.0);
        vec3 view = mat3(gbufferModelView) * point + gbufferModelView[3].xyz;
        if (view.z >= -0.05) discard;
        FragCoord.z = toClipSpace3(view).z;
        if (FragCoord.z <= 0.0 || FragCoord.z >= 1.0) discard;
        gl_FragDepth = FragCoord.z;
        if (bladeY >= 0.0) {
            #if defined ECLIPSE_HORIZON_FADE && VANILLA_CHUNK_FADING > 0
            if (data_in.chunkFade < blueNoise()) discard;
            #endif
            float fade = smoothstep(-0.35, 1.0, bladeY);
            vec3 tint = surfaceTint.rgb;
            if (all(greaterThan(tint, vec3(0.999)))) tint = vec3(0.22, 0.32, 0.11);
            vec3 albedo = tint * fade;
            vec2 lights = clamp(surfaceLightTex.zw * (1.0 + (blueNoise() - 0.5) * 0.005), 0.0, 1.0);
            vec2 encoded = clamp(encodeNormal(facing), 0.0, 1.0);
            vec3 flatN = 0.5 + 0.5 * facing;
            float occlusion = 1.0 - surfaceTint.a * fade;
            // Match the deferred mask, material and SSS channels in
            // all_solid.fsh, including the LabPBR override for grass.
            #if SSS_TYPE == 0
            float scatter = 0.0;
            #elif SSS_TYPE == 1
            float scatter = 0.65;
            #else
            float scatter = 1.0;
            #endif
            OutAlbedo = vec4(encodeVec2(albedo.r, encoded.x), encodeVec2(albedo.g, encoded.y),
                encodeVec2(albedo.b, lights.x), encodeVec2(lights.y, 0.8));
            OutSpecular = vec4(encodeVec2(0.15, flatN.x), encodeVec2(0.025, flatN.y),
                encodeVec2(scatter, flatN.z), encodeVec2(0.0, occlusion));
            return;
        }
        surfaceTint.rgb *= smoothstep(-30.0, 25.0, length(point));
    }
    #endif
