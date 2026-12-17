    #if defined OVERWORLD_SHADER && defined LIGHTNING_FLASH
    if (horizonBoltSSBO.w > 0.0 && !hand) {
        vec3 surface = mat3(gbufferModelViewInverse) * viewPos + gbufferModelViewInverse[3].xyz;
        if (isSky || length(surface.xz) + 1.0 > length(horizonBoltSSBO.xz)) {
            // Preserve the native mesh before specular overwrites colortex0.
            // colortex14.a is unused by Eclipse's AO and lightmap packing.
            ivec2 pixel = ivec2(gl_FragCoord.xy / RENDER_SCALE);
            float faces = horizonBoltFaces(texelFetch(colortex0, pixel, 0).rgb);
            gl_FragData[1].a = faces * 0.125;
        }
    }
    #endif
