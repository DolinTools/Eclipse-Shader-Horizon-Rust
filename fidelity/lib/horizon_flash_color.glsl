// Horizon draws unlit bolt shells additively over the clear fog color before
// the pack takes over the terrain. Each face adds (114,114,127)/255 * 76/255.
// Prefer the channel with the most headroom, then check the other two.
uniform vec3 fogColor;

float horizonBoltFaces(vec3 sampleColor) {
    const vec3 increment = vec3(34.0, 34.0, 38.0) / 255.0;
    vec3 base = clamp(fogColor, 0.0, 1.0);
    vec3 steps = (sampleColor - base) / increment;
    float count = round(max(max(steps.r, steps.g), steps.b));
    if (count < 1.0 || count > 8.0) return 0.0;
    if (min(min(sampleColor.r, sampleColor.g), sampleColor.b) > 0.995) return 8.0;
    vec3 expected = min(base + count * increment, vec3(1.0));
    return all(lessThan(abs(sampleColor - expected), vec3(0.012))) ? count : 0.0;
}
