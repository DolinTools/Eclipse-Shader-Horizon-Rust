"""Adapt the optional Eclipse grass passes to the Horizon vertex/fragment interface."""
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "fidelity" / "lib"


def source(name):
    return (LIB / (name + ".glsl")).read_text(encoding="utf8")


HEADER = source("grass_header")
FIELDS = "\n" + source("grass_fields")
MAIN = source("grass_main")
VERTEX = source("horizon_grass_vertex")
FRAGMENT = source("horizon_grass_fragment")


def once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected exactly one occurrence of {old!r}")
    return text.replace(old, new, 1)


def tune(text, relative):
    if relative not in ("dimensions/all_solid.vsh", "dimensions/all_solid.fsh"):
        return text
    if "#define ECLIPSE_GRASS_RAYS" in text:
        return text
    settings = '#include "/lib/settings.glsl"'
    text = once(text, settings, settings + "\n" + HEADER)
    if relative.endswith(".vsh"):
        text = once(text, "out DATA {", "out DATA {" + FIELDS)
        condition = "#if !defined ENTITIES && !defined HAND && defined SHADER_GRASS && (defined GRASS_DETECT_FALLOFF || defined GRASS_DETECT_INV_FALLOFF || REPLACE_SHORT_GRASS > 0)\n"
        text = once(text, condition, "#ifdef ECLIPSE_GRASS_VOXELS\n")
        text = once(text, "#if defined SHADER_GRASS && REPLACE_SHORT_GRASS > 0 && defined CUTOUT",
                    "#if defined ECLIPSE_GRASS_VOXELS && REPLACE_SHORT_GRASS > 0")
        text = once(text, "if(length(worldpos) < maxShortGrassRange && data_out.blockID == 12)",
                    "if (data_out.blockID == 12 && length(worldpos + at_midBlock.xyz / 64.0) < min(min(maxShortGrassRange, GRASS_RANGE * 0.72), 0.47 * float(LpvSize)))")
        text = once(text, "void main() {", '#include "/lib/horizon_grass_vertex.glsl"\n\nvoid main() {')
        anchor = "#if defined WAVY_PLANTS && !defined ENTITIES && !defined HAND"
        text = once(text, anchor, "#ifdef ECLIPSE_GRASS_RAYS\n    eclipseGrassProxy(worldpos, worldNormals);\n    #endif\n    " + anchor)
    else:
        text = once(text, "in DATA {", "in DATA {" + FIELDS)
        prefix, body = text.split("void main() {")
        body = body.replace("data_in.lmtexcoord", "surfaceLightTex").replace("data_in.color", "surfaceTint")
        body = once(body, "vec3 FragCoord = gl_FragCoord.xyz;", "vec3 FragCoord = gl_FragCoord.xyz;\n" + MAIN)
        body = once(body, "if(SIGN) ifPOM = false;", "if(SIGN) ifPOM = false;\n    #ifdef ECLIPSE_GRASS_RAYS\n    if (data_in.grassBase.w > 0.0) ifPOM = false;\n    #endif")
        body = body.replace("gl_FragDepth = gl_FragCoord.z;", "gl_FragDepth = FragCoord.z;")
        text = prefix + '#include "/lib/horizon_grass_fragment.glsl"\n\nvoid main() {' + body
    return text


def patch(folder):
    folder = Path(folder)
    if not (folder / "lib/settings.glsl").is_file():
        raise ValueError("Pass the folder containing lib/settings.glsl")
    for suffix in ("gsh", "tes", "tcs"):
        if (folder / f"world0/gbuffers_terrain.{suffix}").exists():
            raise ValueError("Remove terrain geometry/tessellation stages in the Horizon copy first.")
    changes = {}
    for name in ("dimensions/all_solid.vsh", "dimensions/all_solid.fsh"):
        changes[name] = tune((folder / name).read_text(encoding="utf-8"), name)
    changes["lib/horizon_grass_vertex.glsl"] = VERTEX.lstrip()
    changes["lib/horizon_grass_fragment.glsl"] = FRAGMENT.lstrip()
    for name, data in changes.items():
        (folder / name).write_bytes(data.encode("utf-8"))
