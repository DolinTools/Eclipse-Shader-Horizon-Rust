// One workgroup runs before Eclipse builds its shadow matrix. Only a measured
// sky flash can start a search. No image reads or random storm events at idle.
#include "/lib/settings.glsl"
#include "/lib/SSBOs.glsl"
#include "/lib/horizon_flash_color.glsl"

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);
uniform vec3 skyColor;
uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjectionInverse;
uniform sampler2D colortex0;

shared ivec4 boltRows[64];

bool horizonBoltAt(ivec2 p) {
    return horizonBoltFaces(texelFetch(colortex0, p, 0).rgb) > 0.0;
}

vec3 horizonBoltRay(vec2 pixel, vec2 size) {
    vec4 view = gbufferProjectionInverse * vec4(pixel / size * 2.0 - 1.0, 0.0, 1.0);
    return normalize(mat3(gbufferModelViewInverse) * view.xyz);
}

// Each lane finds a horizontal section. Reject split rows so two distinct
// bolts can never produce a light halfway between them.
ivec4 horizonBoltRow(int lane, ivec2 size) {
    int y = (lane * 2 + 1) * size.y / 128;
    int stride = max(1, size.x / 480);
    int left = -1;
    int right = -1;
    bool shell = false;
    for (int x = stride / 2; x < size.x; x += stride) {
        float faces = horizonBoltFaces(texelFetch(colortex0, ivec2(x, y), 0).rgb);
        if (faces == 0.0) continue;
        shell = shell || faces < 8.0;
        if (left < 0) left = x;
        else if (x - right > stride * 2) return ivec4(-1);
        right = x;
    }
    return ivec4(left, right, y, (right - left + stride) * (shell ? 1 : -1));
}

vec4 horizonLocateBolt(ivec2 size) {
    int index = 0;
    while (index < 60 && boltRows[index].x < 0) ++index;
    if (index >= 60) return vec4(0.0);
    ivec4 root = boltRows[index];
    bool shell = root.w > 0;
    root.w = abs(root.w);
    if (root.x < 1 || root.y >= size.x - 1 || root.w > size.x / 4) return vec4(0.0);
    int x = (root.x + root.y) / 2;
    for (int i = 1; i <= 3; ++i) {
        ivec4 row = boltRows[index + i];
        shell = shell || row.w > 0;
        int dx = abs((row.x + row.y) / 2 - x);
        if (row.x < 0 || dx > root.w + (row.z - root.z) * 2 || abs(row.w) > root.w * 3 + 4)
            return vec4(0.0);
    }
    if (!shell) return vec4(0.0);

    // Refine the lowest visible row to a pixel. A cropped base, like an
    // offscreen strike, cannot tell us the distance to the light.
    int y = root.z;
    for (int i = 0; i <= size.y / 64 + 2 && y > 1; ++i) {
        if (horizonBoltAt(ivec2(x, y - 1))) { --y; continue; }
        if (x > 1 && horizonBoltAt(ivec2(x - 1, y - 1))) { --x; --y; continue; }
        if (x < size.x - 2 && horizonBoltAt(ivec2(x + 1, y - 1))) { ++x; --y; continue; }
        break;
    }
    if (y < 2 || root.z - y > size.y / 64 + 1) return vec4(0.0);
    int slice = y + max(2, root.w / 4);
    if (slice >= size.y || !horizonBoltAt(ivec2(x, slice))) return vec4(0.0);
    int left = x;
    int right = x;
    while (left > 0 && horizonBoltAt(ivec2(left - 1, slice))) --left;
    while (right + 1 < size.x && horizonBoltAt(ivec2(right + 1, slice))) ++right;
    if (left < 1 || right >= size.x - 1 || right - left < 4 || right - left > size.x / 4)
        return vec4(0.0);

    // The outermost of the four square shells has a base of 2 * 0.7 * 0.9
    // blocks. Its horizontal angular width gives a first range estimate.
    vec2 dims = vec2(size);
    vec2 foot = vec2(float(left + right + 1) * 0.5, float(y));
    vec3 ray = horizonBoltRay(foot, dims);
    if (length(ray.xz) < 0.25) return vec4(0.0);
    vec2 a = normalize(horizonBoltRay(vec2(float(left), foot.y), dims).xz);
    vec2 b = normalize(horizonBoltRay(vec2(float(right + 1), foot.y), dims).xz);
    vec2 direction = normalize(ray.xz);
    float range = 1.26 * (abs(direction.x) + abs(direction.y)) / max(length(a - b), 0.0001);
    if (range < 3.0 || range > 160.0) return vec4(0.0);
    vec3 relative = ray * (range / length(ray.xz)) + gbufferModelViewInverse[3].xyz;
    horizonFootSSBO = vec4(foot / dims, 0.0, 1.0);
    return vec4(relative, 1.0);
}

void main() {
    int index = int(gl_LocalInvocationIndex);
    vec4 history = horizonSkySSBO;
    const vec3 flashTint = vec3(0.8, 0.8, 1.0);
    vec3 delta = (flashTint - history.rgb) * 0.22;
    vec3 motion = cameraPosition - previousCameraPosition;
    bool activeFlash = false;
    #ifdef LIGHTNING_FLASH
        float tolerance = history.w > 1.5 ? min(0.043, length(delta) * 0.45) : 0.0105;
        activeFlash = history.w > 0.5 && length(motion) < 8.0 && length(delta) > 0.031
            && length(skyColor - history.rgb - delta) < tolerance;
    #endif
    bool tracking = history.w > 1.5 && horizonBoltSSBO.w > 0.0;
    if (activeFlash && !tracking)
        boltRows[index] = horizonBoltRow(index, textureSize(colortex0, 0));
    barrier();
    if (index != 0) return;

    if (!activeFlash) {
        horizonSkySSBO = vec4(skyColor, 1.0);
        horizonBoltSSBO = vec4(0.0);
        horizonFootSSBO = vec4(0.0);
        return;
    }
    vec3 base = clamp((skyColor - 0.22 * flashTint) / 0.78, 0.0, 1.0);
    horizonSkySSBO = vec4(mix(history.rgb, base, 0.31), 2.0);
    if (tracking) {
        vec3 last = horizonFootSSBO.w > 1.5 ? horizonFootSSBO.xyz : horizonBoltSSBO.xyz;
        horizonBoltSSBO = vec4(last - motion, 1.0);
        horizonFootSSBO = vec4(0.0);
    } else {
        horizonFootSSBO = vec4(0.0);
        horizonBoltSSBO = horizonLocateBolt(textureSize(colortex0, 0));
    }
}
