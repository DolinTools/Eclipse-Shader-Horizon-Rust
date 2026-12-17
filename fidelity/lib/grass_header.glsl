// The Horizon terrain path has no tessellation or geometry stages.
// Keep the deferred grass mask but build the blades in the surface shader.
#if defined SHADER_GRASS && defined WORLD && defined OVERWORLD_SHADER && !defined ENTITIES && !defined BLOCKENTITIES && !defined HAND && !defined COLORWHEEL
    #if defined IS_LPV_ENABLED && (REPLACE_SHORT_GRASS > 0 || (!defined CUTOUT && (defined GRASS_DETECT_FALLOFF || defined GRASS_DETECT_INV_FALLOFF)))
        #define ECLIPSE_GRASS_VOXELS
    #endif
    #if !defined CUTOUT && (REPLACE_SHORT_GRASS < 2 || defined ECLIPSE_GRASS_VOXELS)
        #define ECLIPSE_GRASS_RAYS
    #endif
#endif
#undef SHADER_GRASS
