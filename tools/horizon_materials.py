"""Recover a small set of missing terrain IDs from Horizon's atlas."""
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "fidelity" / "lib"


def patch(folder: Path):
    def edit(file, old, new):
        target = folder / file
        text = target.read_text(encoding="utf-8")
        if text.count(old) != 1:
            raise ValueError(f"Unexpected terrain input in {file} near {old!r}")
        target.write_bytes(text.replace(old, new).encode("utf-8"))

    source = "horizon_materials.glsl"
    (folder / "lib" / source).write_bytes((LIB / source).read_text(encoding="utf-8").encode("utf-8"))
    # Two banks of 1024 32-bit entries after the item-material table.
    edit("shaders.properties", "bufferObject.4 = 3072", "bufferObject.4 = 11264")
    edit("lib/SSBOs.glsl", "uvec2 horizonItems[256];", "uvec2 horizonItems[256];\n    uint horizonSprites[2048];")
    edit("dimensions/setup.csh", "void main() {", """void main() {
    uint spriteSlot = gl_GlobalInvocationID.x + gl_GlobalInvocationID.y * 48u;
    if (spriteSlot < 2048u) horizonSprites[spriteSlot] = 0u;""")

    # The same includes also draw the hand and entities. Only terrain
    # programs define ECLIPSE_HORIZON_TERRAIN and receive block sources.
    for name in ("all_solid", "all_translucent"):
        path = folder / f"dimensions/{name}.vsh"
        text = path.read_text(encoding="utf-8")
        if text.count("void main() {") != 1:
            raise ValueError(f"Missing terrain entry point in {name}")
        head, body = text.split("void main() {")
        mid = "in vec4 mc_midTexCoord;\n" if name == "all_translucent" else ""
        translucent = "true" if name == "all_translucent" else "false"
        body = body.replace("mc_Entity.x", "horizonMaterial")
        bridge = f"""#ifdef ECLIPSE_HORIZON_TERRAIN
{mid}#include "/lib/horizon_materials.glsl"
#endif

void main() {{
    float horizonMaterial = mc_Entity.x;
    #ifdef ECLIPSE_HORIZON_TERRAIN
        horizonMaterial = eclipseAtlasMaterial(horizonMaterial, mc_midTexCoord.xy, {translucent});
    #endif"""
        path.write_bytes((head + bridge + body).encode("utf-8"))

    # The shadow draw also sees terrain outside the camera. Resolve once and
    # pass the same material to the voxel writer and the wind / shadow test.
    edit("world0/shadow.vsh", "\n\tuniform int renderStage;\n", "\n")
    edit("world0/shadow.vsh", "in vec4 mc_Entity;", """in vec4 mc_Entity;
#define ECLIPSE_HORIZON_CASTER
uniform int renderStage;
float horizonCaster;""")
    edit("world0/shadow.vsh", "void main() {", """#include "/lib/horizon_materials.glsl"

void main() {
    horizonCaster = mc_Entity.x;
    bool transparentCast = renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT;
    if (transparentCast || renderStage == MC_RENDER_STAGE_TERRAIN_SOLID ||
        renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT || renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT_MIPPED)
        horizonCaster = eclipseAtlasMaterial(horizonCaster, mc_midTexCoord.xy, transparentCast);""")
    edit("world0/shadow.vsh", "int blockId = int(mc_Entity.x + 0.5);",
         "int blockId = int(horizonCaster + 0.5);")
    edit("lib/voxel_write.glsl", "float blockID = mc_Entity.x;", """#ifdef ECLIPSE_HORIZON_CASTER
            float blockID = horizonCaster;
        #else
            float blockID = mc_Entity.x;
        #endif""")
