// A section can arrive without per-quad block states. Horizon still supplies
// the sprite midpoint. Keep a small, atlas-local lookup of materials observed
// on complete faces. The solid and translucent passes use independent banks.
uint eclipseAtlasKey(vec2 mid) {
    // An invertible permutation. The slot and tag together retain all 32 bits.
    uint k = packUnorm2x16(mid);
    k ^= k >> 16u;
    k *= 0x7feb352du;
    k ^= k >> 15u;
    k *= 0x846ca68bu;
    return k ^ (k >> 16u);
}

float eclipseAtlasMaterial(float supplied, vec2 mid, bool translucent) {
    // Only materials with a distinctive sprite are eligible. The bottom of a
    // grass block shares its texture with dirt, so never register that face.
    int id = int(supplied);
    if (id >= 0) {
        bool eligible = translucent ? id == 8 || id == 336 :
            id == 56 || id == 12 || id == 13 || id == 14 || id == 15 ||
            id == 21 || id == 54 || id == 55 || id == 199 ||
            (id == 85 && gl_Normal.y > 0.95);
        if (!eligible) return supplied;
    }
    uint k = eclipseAtlasKey(mid);
    if (k == 0u) return supplied;
    uint slot = (k & 1023u) + (translucent ? 1024u : 0u);
    uint tag = k & 0xfffffc00u;
    uint seen = horizonSprites[slot];
    if (id >= 0) {
        uint value = tag | uint(id);
        if (seen == 0u) seen = atomicCompSwap(horizonSprites[slot], 0u, value);
        // Different sprites sharing a slot fail the tag check. If a single
        // sprite carries two material IDs, stop guessing for that sprite.
        if (seen != 0u && (seen & 0xfffffc00u) == tag && seen != value)
            atomicOr(horizonSprites[slot], 1023u);
        return supplied;
    }
    if ((seen & 0xfffffc00u) != tag) return supplied;
    uint recovered = seen & 1023u;
    if (recovered == 0u || recovered == 1023u) return supplied;
    if (recovered == 85u && gl_Normal.y < 0.95) return supplied;
    return float(recovered);
}
