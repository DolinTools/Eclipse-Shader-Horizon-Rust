#ifdef ECLIPSE_GRASS_RAYS
// One stratified blade in each grid cell. Integer coordinates keep the
// roots attached to the block when the camera crosses a chunk boundary.
vec3 eclipseGrassRandom(vec2 cell) {
    vec3 seed = fract(cell.xyx * vec3(0.1031, 0.1030, 0.0973));
    seed += dot(seed, seed.yzx + 33.33);
    return fract((seed.xxy + seed.yzz) * seed.zyx);
}

// Triangle counts from the original triangular patch tessellation. Each
// inner ring contributes three times its subdivision level in vertices.
// The thresholds are blended to avoid popping as the camera crosses them.
float eclipseGrassCount(float dist) {
    #if GRASS_DENSITY == 3
    float blades = mix(180.0, 134.0, smoothstep(9.0, 11.0, dist));
    blades = mix(blades, 62.0, smoothstep(18.5, 21.5, dist));
    return mix(blades, 36.0, smoothstep(24.0, 26.0, dist));
    #elif GRASS_DENSITY == 2
    float blades = mix(134.0, 62.0, smoothstep(11.5, 14.5, dist));
    return mix(blades, 36.0, smoothstep(20.5, 23.5, dist));
    #elif GRASS_DENSITY == 1
    float blades = mix(80.0, 62.0, smoothstep(9.0, 11.0, dist));
    return mix(blades, 36.0, smoothstep(18.5, 21.5, dist));
    #else
    float blades = mix(68.0, 36.0, smoothstep(9.0, 11.0, dist));
    return mix(blades, 20.0, smoothstep(18.5, 21.5, dist));
    #endif
}

// Assign blades to two or three sheared grids. This permits crossing and
// curved tips without tracing every neighbour of the current grid cell.
#if GRASS_QUALITY == 2
const int eclipseGrassLayers = 3;
#elif GRASS_QUALITY == 1
const int eclipseGrassLayers = 2;
#else
const int eclipseGrassLayers = 1;
#endif
#if GRASS_DENSITY == 3
const float eclipseGrassMax = 180.0;
#elif GRASS_DENSITY == 2
const float eclipseGrassMax = 134.0;
#elif GRASS_DENSITY == 1
const float eclipseGrassMax = 80.0;
#else
const float eclipseGrassMax = 68.0;
#endif
const float eclipseGrassCells = ceil(sqrt(eclipseGrassMax / float(eclipseGrassLayers)));

// Traverse just the cells crossed by this ray. The hit distance is also
// the far bound for subsequent layers and shortens their DDA traversal.
void eclipseGrassLayer(vec3 origin, vec3 ray, vec2 bend, vec2 anchor, float probability,
                       float height, float boxHeight, float width, vec2 horizontal,
                       inout float hit, inout vec2 root, inout vec3 facing, inout float bladeY) {
    vec3 start = origin;
    vec3 dir = ray;
    start.xz -= bend * start.y;
    dir.xz -= bend * dir.y;
    vec3 inv = mix(vec3(-1.0), vec3(1.0), greaterThanEqual(dir, vec3(0.0))) / max(abs(dir), vec3(0.000001));
    vec3 a = (vec3(-0.5, 0.0, -0.5) - start) * inv;
    vec3 b = (vec3(0.5, boxHeight, 0.5) - start) * inv;
    vec3 entry = min(a, b);
    vec3 exitPlane = max(a, b);
    float nearT = max(max(entry.x, entry.y), max(0.05, entry.z));
    float farT = min(min(exitPlane.x, exitPlane.y), min(exitPlane.z, hit));
    if (nearT >= farT) return;

    const float cells = eclipseGrassCells;
    vec2 startCell = (start.xz + dir.xz * nearT + 0.5) * cells;
    vec2 grid = clamp(floor(startCell), vec2(0.0), vec2(cells - 1.0));
    vec2 signStep = mix(vec2(-1.0), vec2(1.0), greaterThanEqual(dir.xz, vec2(0.0)));
    vec2 dt = abs(inv.xz) / cells;
    vec2 boundary = grid + max(signStep, vec2(0.0));
    vec2 next = nearT + abs(boundary - startCell) * dt;
    vec2 planar = dir.xz;
    float invPlanar = inversesqrt(max(0.000001, dot(planar, planar)));
    vec2 projected = planar * (invPlanar * invPlanar);
    float shoulderSpan = width * abs(dir.y) * invPlanar / 0.21;
    vec2 right = vec2(horizontal.y, -horizontal.x);
    vec4 edges = data_in.grassEdges;
    for (int stepIndex = 0; stepIndex < 2 * int(cells); stepIndex++) {
        float edge = min(farT, min(next.x, next.y));
        vec3 random = eclipseGrassRandom(anchor + grid);
        if (random.z < probability) {
            vec2 cellCentre = (grid + 0.5) / cells - 0.5;
            vec2 delta = (random.xy - 0.5) * 0.82;
            vec2 centre = cellCentre + delta / cells;
            vec4 range = vec4(centre.x, -centre.x, centre.y, -centre.y) + 0.5;
            float edgeHeight = clamp(dot(range * range, edges), -BASE_GRASS_HEIGHT * BASE_GRASS_HEIGHT, SHORT_GRASS_HEIGHT);
            float peak = height * (1.0 + 0.5 * edgeHeight / BASE_GRASS_HEIGHT);
            peak *= 0.953 + 0.047 * fract(17.31 * random.z);
            float lower = nearT;
            float upper = edge;
            if (abs(dir.y) > 0.00001) {
                float tip = (peak - start.y) / dir.y;
                if (dir.y < 0.0) lower = max(lower, tip);
                else upper = min(upper, tip);
            }
            if (lower < upper) {
                float test = clamp(dot(centre - start.xz, projected), lower, upper);
                float fraction = clamp((start.y + dir.y * test) / peak, 0.0, 1.0);
                vec2 randomBend = (fract(random.yx * vec2(7.37, 13.71)) - 0.5) * (1.46 * GRASS_RANDOMNESS);
                vec2 offset = randomBend * fraction * fraction;
                #if GRASS_QUALITY == 2
                offset -= bend * (peak * cells * 0.58 * fraction * (1.0 - fraction));
                #endif
                vec2 tipAxis = clamp(delta + offset, vec2(-0.46), vec2(0.46));
                vec2 axis = cellCentre + tipAxis / cells;
                test = clamp(dot(axis - start.xz, projected), lower, upper);
                if (abs(dir.y) > 0.001) {
                    float shoulder = (0.79 * peak - start.y) / dir.y;
                    float stepIn = min(1.0, shoulderSpan / peak);
                    test = mix(test, clamp(shoulder, lower, upper), stepIn * step(0.79, fraction));
                }
                float y = start.y + dir.y * test;
                float f = clamp(y / peak, 0.0, 1.0);
                vec2 residual = start.xz + planar * test - axis;
                float radial = dot(residual, residual);
                // Reject the whole strip before evaluating its three linear
                // shoulder segments and the final pointed triangle.
                float radius = 0.0;
                if (radial < width * width) {
                    float s = 4.0 * f;
                    const float k = GRASS_THICKNESS_FALLOFF;
                    float taper = s < 1.0 ? mix(1.0, k, s)
                        : s < 2.0 ? mix(k, k*k, s - 1.0)
                        : s < 3.0 ? mix(k*k, k*k*k, s - 2.0)
                        : (4.0 - s) * k*k*k;
                    radius = width * taper;
                }
                if (radial < radius * radius) {
                    vec2 tilted = horizontal + right * (0.25 * dot(residual, right) / max(radius, 0.00001));
                    float slope = -dot(tilted, bend + 2.0 * f * randomBend / max(cells * peak, 0.01));
                    facing = normalize(vec3(tilted.x, slope, tilted.y));
                    hit = test;
                    root = centre;
                    bladeY = y;
                    return;
                }
            }
        }
        if (edge >= farT) break;
        if (next.x < next.y) {
            next.x += dt.x;
            grid.x += signStep.x;
        } else {
            next.y += dt.y;
            grid.y += signStep.y;
        }
        nearT = edge;
        if (any(lessThan(grid, vec2(0.0))) || any(greaterThanEqual(grid, vec2(cells)))) break;
    }
}

// The original top face is a separate intersection. A ray that misses
// both ground and blades leaves the background untouched.
bool eclipseGrassHit(out vec3 point, out vec2 root, out vec3 facing, out float bladeY) {
    vec3 eye = gbufferModelViewInverse[3].xyz;
    vec3 base = data_in.grassBase.xyz;
    float height = data_in.grassBase.w;
    float dist = data_in.grassBend.z;
    float boxHeight = height;
    if (any(greaterThan(data_in.grassEdges, vec4(0.0))))
        boxHeight *= 1.0 + 0.5 * SHORT_GRASS_HEIGHT / BASE_GRASS_HEIGHT;
    vec3 ray = normalize(data_in.grassRay);
    vec3 start = eye - base;
    float groundDepth = -start.y / min(ray.y, -0.000001);
    vec2 ground = start.xz + ray.xz * groundDepth;
    bool onGround = ray.y < -0.000001 && groundDepth > 0.05 && all(lessThanEqual(abs(ground), vec2(0.50001)));
    float hit = onGround ? groundDepth : 1.0e6;
    root = ground;
    facing = vec3(0.0, 1.0, 0.0);
    bladeY = -1.0;

    const float cells = eclipseGrassCells;
    float count = eclipseGrassCount(dist);
    float width = min(0.37 / cells, 0.0575 * GRASS_BASE_THICKNESS);
    vec2 anchor = mod(floor((base + cameraPosition).xz), vec2(2048.0)) * 16.0;
    vec2 horizontal = -ray.xz;
    horizontal = dot(horizontal, horizontal) > 0.00001 ? normalize(horizontal) : vec2(0.0, 1.0);
    float spread = 0.40 * GRASS_RANDOMNESS * smoothstep(0.0, 1.0, boxHeight);
    float angle = data_in.grassBend.w;
    vec2 orientation = vec2(cos(angle), sin(angle)) * spread;
    for (int layer = 0; layer < eclipseGrassLayers; layer++) {
        float probability = min(count / (cells * cells) - float(layer), 1.0);
        if (probability <= 0.0) break;
        vec2 bend = (data_in.grassBend.xy + orientation) / boxHeight;
        eclipseGrassLayer(start, ray, bend, anchor, probability, height, boxHeight,
            width, horizontal, hit, root, facing, bladeY);
        #if GRASS_QUALITY == 2
        orientation = mat2(-0.5, 0.8660254, -0.8660254, -0.5) * orientation;
        #else
        orientation = -orientation;
        #endif
        anchor += vec2(211.0, 537.0);
    }
    point = eye + ray * hit;
    return onGround || bladeY >= 0.0;
}
#endif
