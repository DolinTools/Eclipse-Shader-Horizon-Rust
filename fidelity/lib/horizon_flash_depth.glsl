// The bolt is additive, so it has no depth of its own. Refine the estimate
// only when the opaque surface at the base agrees with the shell width.
// Keep this frame's light and shadow matrix in sync by applying it next frame.
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjectionInverse;

void horizonRefineBolt() {
    if (horizonFootSSBO.w != 1.0) return;
    vec2 uv = horizonFootSSBO.xy;
    ivec2 p = ivec2(uv * RENDER_SCALE * vec2(textureSize(depthtex2, 0)));
    float depth = texelFetch(depthtex2, p, 0).r;
    if (depth <= 0.0 || depth >= 1.0) return;
    vec4 point = gbufferProjectionInverse * vec4(vec3(uv, depth) * 2.0 - 1.0, 1.0);
    if (point.w < 0.0001) return;
    vec3 origin = (gbufferModelViewInverse * vec4(point.xyz / point.w, 1.0)).xyz;
    if (distance(origin, horizonBoltSSBO.xyz) <= max(1.0, length(origin) * 0.12))
        horizonFootSSBO = vec4(origin, 2.0);
}
