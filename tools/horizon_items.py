"""Restore dropped-item LPV emission from actual item materials on Horizon."""
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "fidelity" / "lib"
ENABLED = "defined IS_LPV_ENABLED && defined LPV_ENTITY_LIGHTS && defined RENDER_ENTITY_SHADOWS"


def patch(folder: Path):
    """Register item faces in the hand pass and reuse Eclipse's voxel writer."""
    def edit(name, before, after):
        path = folder / name
        text = path.read_text(encoding="utf-8")
        if text.count(before) != 1:
            raise ValueError(f"Unexpected Eclipse source in {name} near {before!r}")
        path.write_bytes(text.replace(before, after).encode("utf-8"))

    source = "horizon_items.glsl"
    (folder / "lib" / source).write_bytes((LIB / source).read_text(encoding="utf-8").encode("utf-8"))
    edit("entity.properties", "entity.1607=item_frame item_display",
         "entity.1607=item_frame item_display\nentity.1615=minecraft:item")

    # Use 2 KiB in buffer 4. The lookup holds no positions or illumination.
    edit("shaders.properties", "bufferObject.4 = 1024", "bufferObject.4 = 3072")
    edit("lib/SSBOs.glsl", "vec2 rodExposureDepthSSBO;",
         "vec2 rodExposureDepthSSBO;\n    uvec2 horizonItems[256];")
    edit("dimensions/setup.csh", "void main() {",
         '#include "/lib/SSBOs.glsl"\n\nvoid main() {')
    edit("dimensions/setup.csh", "if (blockId >= 2048) return;",
         "if (blockId >= 2048) return;\n        if (blockId < 256) horizonItems[blockId] = uvec2(0u);")

    edit("dimensions/all_solid.vsh", "void main() {", f"""#if defined HAND && {ENABLED}
    uniform int currentRenderedItemId;
    #include "/lib/horizon_items.glsl"
#endif

void main() {{
    #if defined HAND && {ENABLED}
        if (currentRenderedItemId > 100 && currentRenderedItemId < 276)
            horizonItemMaterial(currentRenderedItemId);
    #endif""")

    # The Overworld has a separate shadow program for entities. Both other
    # dimensions use the same shadow source for terrain and entities.
    include = '#include "/lib/voxel_write.glsl"'
    for name in ("world0/shadow_entities.vsh", "world1/shadow.vsh", "world-1/shadow.vsh"):
        extra = ""
        if name == "world-1/shadow.vsh":
            extra += '#include "/lib/SSBOs.glsl"\n'
        if name != "world0/shadow_entities.vsh":
            extra += "in vec4 mc_midTexCoord;\n"
        edit(name, include, f"""#if {ENABLED}
{extra}#define HORIZON_ITEM_SHADOW
#include "/lib/horizon_items.glsl"
#endif
{include}""")

    name = "lib/voxel_write.glsl"
    guard = "#if defined LPV_ENTITY_LIGHTS && !defined COLORWHEEL"
    edit(name, guard, guard + """
        int voxelItemId = currentRenderedItemId;
        #ifdef HORIZON_ITEM_SHADOW
            if (renderStage == MC_RENDER_STAGE_ENTITIES && entityId == 1615 && voxelItemId <= 0)
                voxelItemId = horizonItemMaterial(0);
        #endif""")
    edit(name, "currentRenderedItemId > 100 && currentRenderedItemId < 276",
         "voxelItemId > 100 && voxelItemId < 276")
    edit(name, "voxelId = uint(currentRenderedItemId);", "voxelId = uint(voxelItemId);")
