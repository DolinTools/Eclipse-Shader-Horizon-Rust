#ifdef ECLIPSE_GRASS_RAYS
// Use the existing top quad as the conservative projection of a grass
// patch. Its original four corners are also passed to the fragment shader
// to reconstruct the exact UV rotation and corner lighting on the ground.
void eclipseGrassProxy(inout vec3 position, vec3 normal) {
    data_out.grassBase = vec4(0.0);
    data_out.grassBend = vec4(0.0);
    data_out.grassEdges = vec4(0.0);
    data_out.grassRay = vec3(0.0);
    data_out.grassCorner = vec2(0.0);
    vec3 eye = gbufferModelViewInverse[3].xyz;
    vec3 owner = position + at_midBlock.xyz * (1.0 / 64.0);

    if (data_out.blockID != 85 || normal.y < 0.98) return;
    // Skip partial quads from custom models and unowned distant tiles.
    if (any(greaterThan(abs(abs(at_midBlock.xz) - 32.0), vec2(0.005)))) return;
    vec3 base = vec3(owner.x, position.y, owner.z);
    float dist = length(base - eye);
    if (dist > GRASS_RANGE || dist < 0.78) return;
    float fade = 1.0 - smoothstep(GRASS_RANGE * 0.72, GRASS_RANGE, dist);
    // Match the tip heights of the 7/5/3/1 triangle strips.
    float bladeHeight = 0.5625;
    #if GRASS_QUALITY == 2
    bladeHeight = mix(0.55, bladeHeight, smoothstep(2.0, 3.0, dist));
    #endif
    #if GRASS_QUALITY == 0
    bladeHeight = mix(bladeHeight, 0.625, smoothstep(9.0, 11.0, dist));
    #else
    bladeHeight = mix(bladeHeight, 0.625, smoothstep(14.0, 16.0, dist));
    #endif
    float height = BASE_GRASS_HEIGHT * bladeHeight * fade;
    float boxHeight = height;
    vec4 edges = vec4(0.0);
    #ifdef ECLIPSE_GRASS_VOXELS
    #if REPLACE_SHORT_GRASS == 2
    if (dist >= float(LpvSize) * 0.47) return;
    #endif
    if (dist < float(LpvSize) * 0.47) {
        ivec3 cell = ivec3(GetLpvPosition(owner));
        bool tall = false;
        #if REPLACE_SHORT_GRASS > 0
        uint top = GetVoxelBlock(cell + ivec3(0, 1, 0));
        tall = top == 12u || top > 4000u;
        #if REPLACE_SHORT_GRASS == 2
        if (!tall) return;
        #endif
        if (tall) {
            height += 0.5 * SHORT_GRASS_HEIGHT * bladeHeight * fade;
            boxHeight = height;
        }
        #endif
        #if defined GRASS_DETECT_FALLOFF || defined GRASS_DETECT_INV_FALLOFF
        if (!tall) for (int i = 0; i < 4; i++) {
            ivec3 d = i < 2 ? ivec3(1 - 2*i, 0, 0) : ivec3(0, 0, 5 - 2*i);
            #ifdef GRASS_DETECT_INV_FALLOFF
            uint adjacent = GetVoxelBlock(cell + d + ivec3(0, 1, 0));
            if (adjacent > 4000u || adjacent == 12u || (adjacent > 80u && adjacent < 86u)
                || adjacent == 503u || (adjacent > 406u && adjacent < 440u)) {
                edges[i] = 1.0;
                continue;
            }
            #endif
            #ifdef GRASS_DETECT_FALLOFF
            if (GetVoxelBlock(cell + d) != 85u) edges[i] = -1.0;
            #endif
        }
        if (any(greaterThan(edges, vec4(0.0))))
            boxHeight += 0.5 * SHORT_GRASS_HEIGHT * bladeHeight * fade;
        #endif
    }
    #endif
    if (height < 0.025) return;

    // Same travelling wave and player push as all_solid.gsh. Bend at the
    // tip only. The analytical ray is sheared in the opposite direction.
    vec3 world = base + cameraPosition;
    vec2 wind = calcWave(world) * (8.0 * GRASS_WAVY_STRENGTH);
    float curve = smoothstep(0.0, 1.0, height);
    vec3 feet = base + relativeEyePosition + vec3(0.0, 1.0, 0.0);
    float touch = (1.0 - smoothstep(0.05, 0.65, length(feet.xz)))
                * (1.0 - smoothstep(0.2, 1.0, abs(feet.y)));
    vec2 push = feet.xz / max(length(feet.xz), 0.01) * touch * 0.70;
    vec2 side = vec2(edges.y - edges.x, edges.w - edges.z) * 0.055;
    vec2 sway = (wind * curve + side + push) * curve;
    sway = clamp(sway, vec2(-0.36), vec2(0.36));

    // Tilt the independent grids about a world-anchored azimuth. Their
    // sheared boxes can overlap, so a tip may cross the next blade's root.
    float twist = textureLod(noisetex, world.xz * 0.127, 0.0).a * 6.2831853;
    float spread = 0.40 * GRASS_RANDOMNESS * smoothstep(0.0, 1.0, boxHeight);
    vec3 middle = base + vec3(sway.x, boxHeight, sway.y) * 0.5;
    vec3 toPatch = middle - eye;
    float lengthToPatch = length(toPatch);
    vec3 dir = toPatch / max(lengthToPatch, 0.001);
    vec3 right = vec3(-dir.z, 0.0, dir.x);
    right = dot(right, right) > 0.00001 ? normalize(right) : vec3(1.0, 0.0, 0.0);
    vec3 up = normalize(cross(right, dir));
    vec3 box = vec3(0.502 + spread + 0.5 * abs(sway.x), 0.5 * boxHeight, 0.502 + spread + 0.5 * abs(sway.y));
    float inflate = lengthToPatch / max(0.07, lengthToPatch - dot(abs(dir), box));
    vec2 extent = vec2(dot(abs(right), box), dot(abs(up), box)) * inflate;
    vec2 corner = -at_midBlock.xz / 64.0;
    vec2 screen = 2.0 * corner * vec2(1.0, -1.0) * extent;
    position = middle + right * screen.x + up * screen.y;
    data_out.grassBase = vec4(base, height);
    data_out.grassBend = vec4(sway, dist, twist);
    data_out.grassEdges = edges;
    data_out.grassRay = position - eye;
    data_out.grassCorner = corner;
}
#endif
