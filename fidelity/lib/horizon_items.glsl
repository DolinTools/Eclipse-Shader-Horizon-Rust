// The hand and dropped items share the entity atlas. Only hand draws receive
// the real block ID. Learn emissive faces from those draws, then verify the
// geometry and atlas contents before using their ID for a dropped item.
in float horizonTier;
uniform sampler2D gtexture;

int horizonItemMaterial(int handId) {
    if (horizonTier < 0.5) return 0;
    ivec2 atlas = textureSize(gtexture, 0);
    vec2 uv = mc_midTexCoord.xy;
    vec2 extent = abs(uv - gl_MultiTexCoord0.xy) * 2.0 * vec2(atlas);
    // Ignore the one-pixel strips around generated item models.
    if (any(lessThan(extent, vec2(1.5)))) return 0;

    uint key = packUnorm2x16(uv);
    uint slot = ((key ^ (key >> 16u)) * 0x9e3779b9u) >> 24u;
    if (key == 0u) return 0;
    #ifdef HAND
        uint prior = atomicCompSwap(horizonItems[slot].x, 0u, key);
        if (prior != 0u && prior != key) return 0;
    #else
        uvec2 entry = horizonItems[slot];
        if (entry.x != key) return 0;
    #endif

    // Derive both probes from the quantized UV, so rasterization order
    // and the item's pose cannot change the sampled pixels.
    ivec2 dim = ivec2(round(extent));
    ivec2 mid = ivec2(unpackUnorm2x16(key) * vec2(atlas));
    ivec2 side = mid + ivec2(dim.x, -dim.y) / 4;
    uint a = packUnorm4x8(texelFetch(gtexture, clamp(mid, ivec2(0), atlas - 1), 0));
    uint b = packUnorm4x8(texelFetch(gtexture, clamp(side, ivec2(0), atlas - 1), 0));
    uint layoutKey = uint(atlas.x) ^ (uint(atlas.y) << 16u);
    uint shape = uint(dim.x) ^ (uint(dim.y) << 12u) ^ (uint(horizonTier) << 24u);
    const uint faceMask = 0x3ff00000u;
    const uint colorMask = 0x000fff00u;
    const uint animated = 0x40000000u;
    const uint rejected = 0x80000000u;
    uint coverage = (a >> 24u) | ((b >> 24u) << 8u);
    uint face = ((layoutKey * 0x85ebca6bu ^ shape ^ coverage) * 0x9e3779b9u) & faceMask;
    uint color = (((a * 0x85ebca6bu ^ b) * 0xc2b2ae35u) >> 12u) & colorMask;
    #ifdef HAND
        // A changing color on the same face of the same material means an
        // animated sprite. Conflicting IDs or geometry disqualify the entry.
        uint value = face | color | uint(handId - 100);
        uint old = atomicCompSwap(horizonItems[slot].y, 0u, value);
        if (old != 0u && old != value) {
            bool same = ((old ^ value) & (faceMask | 255u)) == 0u;
            atomicOr(horizonItems[slot].y, same ? animated : rejected);
        }
        return 0;
    #else
        if ((entry.y & (faceMask | rejected)) != face) return 0;
        if ((entry.y & animated) == 0u && (entry.y & colorMask) != color) return 0;
        return int(entry.y & 255u) + 100;
    #endif
}
