"""Package Eclipse for Horizon's built-in GLSL loader. Requires Python 3.10+."""

import argparse
from hashlib import sha256
from pathlib import Path, PurePosixPath
import re
from tempfile import TemporaryDirectory
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

import horizon_grass
import horizon_items
import horizon_lightning
import horizon_materials

VERSION = "0.6.0"
UPSTREAM = "ff4b14fac008cf7fc1d2adf89f1e5a7047d6c4c8"
# Hash the files we actually use, independent of the ZIP root, compression or
# timestamps. The branch ZIP and the pinned commit ZIP have different roots.
INPUT_HASH = "ea2aef64f0c61865dcc5e515da880fd9b2ef8c35af7af8aee025fcfa9fe3e304"
ARCHIVE = f"Eclipse-Horizon-Fidelity-{VERSION}.zip"
# Only shader programs, their inputs and upstream credit notices can enter the pack.
FORMATS = {".fsh", ".vsh", ".csh", ".glsl", ".properties", ".json", ".png", ".mcmeta", ".lang"}
NOTICES = {"CREDITS.txt", "LICENSE.md"}
ROOTS = {"dimensions", "lang", "lib", "photonics", "texture", "world-1", "world0", "world1",
         "world0_with_aether_flag", "world0_with_twilight_forest_flag"}
# Match the tested Eclipse profile. Keep these visible and editable in Shader Settings.
DEFINES = {
    "CUSTOM_SHADOWS_QUALITY": "2", "CloudLayer3": True, "EMISSIVE_ORES": "1",
    "FISHEYE_EFFECT": True, "LPV_HANDHELD_SHADOWS_QUALITY": "1",
    "QUARTER_RES_SSR": False, "WATER_SIM_DISTANCE": "3", "indirect_effect": "SSAO_HQ",
}


def change(text, old, new):
    """Fail at the first incompatible edit instead of silently losing a feature."""
    if text.count(old) != 1:
        raise ValueError(f"Unexpected upstream source near {old!r}. Expected Eclipse {UPSTREAM}.")
    return text.replace(old, new, 1)


def setting(text, name, value):
    pattern = rf"(?m)^([ \t]*)(?://[ \t]*)?#define[ \t]+{re.escape(name)}\b"
    if isinstance(value, bool):
        new = r"\1" + ("" if value else "// ") + "#define " + name
    else:
        pattern += r"[ \t]+[^\s/]+"
        new = rf"\1#define {name} {value}"
    result, count = re.subn(pattern, new, text)
    if count != 1:
        raise ValueError(f"Expected exactly one setting for {name}, found {count}")
    return result


def properties(text):
    # The loader applies local values before inherited ones. VERY_HIGH already
    # includes all four cloud layers, full reflections, SSAO HQ and the LPV.
    text = change(text, "profile.POTATO =",
                  "profile.HORIZON_FIDELITY = !SHADER_GRASS_SETTING FISHEYE_EFFECT EMISSIVE_ORES:1 "
                  "ECLIPSE_TEXTURE_FILTER:1 profile.VERY_HIGH\n"
                  "profile.HORIZON_BALANCED = VL_RENDER_SCALE:0.5 profile.HORIZON_FIDELITY\n"
                  "profile.POTATO =")
    text = change(text, "SHADER_VERSION_LABEL <profile>     \\\n<empty> <empty>",
                  "SHADER_VERSION_LABEL <profile>     \\\nVL_RENDER_SCALE SHADER_GRASS_SETTING")
    text = change(text, "VANILLA_CHUNK_FADING <empty>", "VANILLA_CHUNK_FADING ECLIPSE_TEXTURE_FILTER")
    # Horizon accepts compute shaders, storage images and the light emission
    # attribute. The grass adapter uses vertex and fragment stages only.
    text = change(text, "iris.features.required = SSBO COMPUTE_SHADERS",
                  "iris.features.required = SSBO COMPUTE_SHADERS CUSTOM_IMAGES BLOCK_EMISSION_ATTRIBUTE")
    text = change(text, "CUSTOM_IMAGES BLOCK_EMISSION_ATTRIBUTE TESSELLATION_SHADERS FADE_VARIABLE TEXTURE_FILTERING",
                  "FADE_VARIABLE")
    text = change(text, "#ifndef SHADER_GRASS_SETTING\niext.tessellation.gbuffers_terrain=false\n"
                  "iext.geometry.gbuffers_terrain=false\n#endif",
                  "# Horizon grass uses the terrain vertex and fragment programs.")
    text = change(text, " WAVING_MULTIPART_GRASS SHADER_GRASS_UNSUPPORTED_FIX", " WAVING_MULTIPART_GRASS")
    text = change(text, "uniform.float.snowAmount = 0.0\n#if ShaderSnow == 1",
                  "#if ShaderSnow == 0\n    uniform.float.snowAmount = 0.0\n#endif\n#if ShaderSnow == 1")
    text = change(text, "#ifdef IS_IRIS\n        variable.float.Currenthealth",
                  "#if 1 // Horizon supplies current/max health, air and is_hurt.\n        variable.float.Currenthealth")
    text = change(text, "#if defined IS_IRIS\n        uniform.float.sandStorm",
                  "#if 1 // Horizon reports thunder separately from rain.\n        uniform.float.sandStorm")
    text = text.replace("defined TRANSLUCENT_ENTITIES && defined IS_IRIS", "defined TRANSLUCENT_ENTITIES")
    text = change(text, "#else\nuniform.float.dhVoxyNearPlane = dhNearPlane",
                  "#elif defined DISTANT_HORIZONS\nuniform.float.dhVoxyNearPlane = dhNearPlane")
    # No fake Iris version: Eclipse's pre-1.10.4 voxel contact route supports
    # ripples without depending on an unavailable vehicleInWater uniform.
    return text


def labels(text):
    text = change(text, "§d§lECLIPSE§r - A Bliss Edit", "§d§lECLIPSE§r for Horizon")
    text = change(text, "value.SHADER_VERSION_LABEL.482 = 8.0.3",
                  f"value.SHADER_VERSION_LABEL.482 = {VERSION} (Eclipse 8.0.3)")
    text += "\nprofile.HORIZON_FIDELITY = Horizon Fidelity\n"
    text += "profile.HORIZON_BALANCED = Horizon Balanced\n"
    text += "profile.comment = Balanced uses half-resolution volumetrics. Fidelity uses full resolution.\n"
    text = change(text, "Shader Grass §c(1.21.1+)", "Procedural Grass")
    text = change(text, "Chunks Fade In §c(Iris 1.10.3+)", "Chunk Fade-In")
    text += "\noption.VANILLA_CHUNK_FADING.comment = Uses the chunk fade duration in Horizon's video settings. "
    text += "Set a nonzero duration to see new terrain fade in.\n"
    text += "option.ECLIPSE_TEXTURE_FILTER = Texture Filter\n"
    text += "option.ECLIPSE_TEXTURE_FILTER.comment = Nearest preserves pixel edges. "
    text += "Rotated Grid adds samples to reduce shimmer. Use Game for the standard material sampler.\n"
    text += "value.ECLIPSE_TEXTURE_FILTER.0 = Game\n"
    text += "value.ECLIPSE_TEXTURE_FILTER.1 = Eclipse Nearest\n"
    text += "value.ECLIPSE_TEXTURE_FILTER.2 = Eclipse Rotated Grid\n"
    text += "option.FLASHLIGHT = Flashlight\n"
    text += "option.FLASHLIGHT.comment = Enable a light aimed along the camera direction. "
    text += "Use this switch to turn it off in Horizon.\n"
    text = change(text, "Controls the maximum amount of triangles a blade can have. Low: 3 Triangles. "
                  "Medium: 5 Triangles. High: 7 Triangles",
                  "Controls the number of blade layers on Horizon. Low uses one layer, Medium two and High three.")
    text += "\noption.SHADER_GRASS_SETTING.comment = Draws wind-swept blades on grass blocks. "
    text += "Leave the optional native grass resource pack off. Switching profiles resets this option.\n"
    return text


def adapt(path, text):
    # Enable capabilities separately. Treating the loader as a particular
    # Iris version would also switch on uniforms that Horizon does not supply.
    text = text.replace("IRIS_FEATURE_CUSTOM_IMAGES", "ECLIPSE_HORIZON_IMAGES")
    text = text.replace("MC_GL_ARB_shader_image_load_store", "ECLIPSE_HORIZON_IMAGES")
    text = text.replace("IRIS_FEATURE_BLOCK_EMISSION_ATTRIBUTE", "ECLIPSE_HORIZON_EMISSION")
    text = text.replace("IRIS_FEATURE_FADE_VARIABLE", "ECLIPSE_HORIZON_TERRAIN")
    text = text.replace("IRIS_FEATURE_TEXTURE_FILTERING", "ECLIPSE_HORIZON_FILTER")
    # Only the terrain atlas receives mc_chunkFade. Shared includes are also
    # used for hands, block entities, lightning and mobs, which lack that input.
    if re.fullmatch(r"world[^/]*/gbuffers_(terrain|terrain_cutout|water)\.[vf]sh", path):
        text = change(text, '#include "/dimensions/',
                      '#define ECLIPSE_HORIZON_TERRAIN\n#include "/dimensions/')
    if path == "lib/settings.glsl":
        for name, value in DEFINES.items():
            text = setting(text, name, value)
        text = change(text, "const int shadowMapResolution = 2560;", "const int shadowMapResolution = 3172;")
        text = change(text, "2048 2560 3072 3584 4096", "2048 2560 3072 3172 3584 4096")
        text = change(text, "const float shadowDistance = 128.0;", "const float shadowDistance = 144.0;")
        text = text.replace("#ifdef IS_IRIS", "#if 1 // Horizon player status and translucent entities")
        text = ("#define ECLIPSE_HORIZON_IMAGES\n#define ECLIPSE_HORIZON_EMISSION\n"
                "#define ECLIPSE_TEXTURE_FILTER 1 // [0 1 2]\n"
                "#if ECLIPSE_TEXTURE_FILTER > 0\n#define ECLIPSE_HORIZON_FILTER\n#endif\n") + text
    elif path == "lib/texture_filtering.glsl":
        # Horizon has no textureFilteringMode uniform. Select the original
        # sampling path at compile time, including cutouts in reflections.
        text = change(text, "uniform int textureFilteringMode;",
                      "const int textureFilteringMode = ECLIPSE_TEXTURE_FILTER - 1;")
        text = re.sub(r"\bsampler\b", "inputTex", text)
        text = change(text, " / texelScreenSize + 0.5f", " / max(texelScreenSize, vec2(1e-11)) + 0.5f")
        text = change(text, "log2(effectiveDerivative / minPixelSize)",
                      "log2(max(effectiveDerivative / minPixelSize, 1e-7))")
    elif path == "lib/res_params.glsl":
        text = setting(text, "VL_RENDER_SCALE", "1.0")
    elif path == "lib/gameplay_effects.glsl":
        text = text.replace("#ifdef IS_IRIS", "#if 1 // Horizon player status")
    elif path == "dimensions/final.fsh":
        # Same radial polynomial without 0/0 at the centre of odd-sized views.
        start = text.index("      float dist = length(_texcoord);")
        end = text.index("      _texcoord += vec2(0.5);", start)
        text = text[:start] + "      _texcoord *= 1.0 - FISHEYE_STRENGTH * dot(_texcoord, _texcoord);\n" + text[end:]
        text = change(text, "!defined IS_IRIS || (defined SHADER_GRASS_SETTING",
                      "(defined SHADER_GRASS_SETTING")
        start = text.index("  #ifndef IS_IRIS")
        end = text.index("  #endif", start) + len("  #endif")
        text = text[:start] + "  // Horizon natively compiles the GLSL pipeline." + text[end:]
    elif path in ("dimensions/all_solid.fsh", "dimensions/all_translucent.fsh", "dimensions/all_particles.fsh"):
        # Horizon also supplies relativeEyePosition in third person, so a
        # non-LPV hand light stays attached to the player as the camera moves.
        text = change(text, "#ifdef IS_IRIS\n\t\t\tvec3 playerCamPos =",
                      "#if 1 // Horizon provides relativeEyePosition\n\t\t\tvec3 playerCamPos =")
        if path == "dimensions/all_particles.fsh":
            text = change(text, "#ifdef IS_IRIS\n\t\t\t\tAmbientLightColor *= 2.5;",
                          "#if defined PARTICLES\n\t\t\t\tAmbientLightColor *= 2.5;")
    elif path in ("dimensions/prepare1.csh", "dimensions/prepare2.csh"):
        # The wave pressure and velocity are identically zero outside distFade.
        # Leave two cells for the 30 Hz normal stencil on the second pass.
        target = "waveSim" if path.endswith("1.csh") else "waveSim2"
        margin = 0 if target == "waveSim" else 2
        text = change(text, "if (dist >= resolution.x) return;",
                      f"if (dist >= 0.49 * float(resolution.x) + {margin}.0) {{\n"
                      f"            imageStore({target}, imgCoord, vec4(0.0));\n"
                      "            return;\n        }")
    elif path == "shaders.properties":
        text = properties(text)
    elif path == "lang/en_us.lang":
        text = labels(text)
    return text


def selected(name):
    if name in NOTICES:
        return True
    p = PurePosixPath(name)
    if len(p.parts) < 2 or p.parts[0] != "shaders" or p.suffix not in FORMATS:
        return False
    if len(p.parts) > 2 and p.parts[1] not in ROOTS:
        return False
    return p.suffix != ".lang" or name == "shaders/lang/en_us.lang"


def read_source(archive):
    """Accept a GitHub source archive or a zip rooted at shaders/."""
    with ZipFile(archive) as z:
        roots = [n[:-len("shaders/lib/settings.glsl")] for n in z.namelist()
                 if n.endswith("shaders/lib/settings.glsl")]
        if len(roots) != 1:
            raise ValueError("Expected one Eclipse source folder with shaders/lib/settings.glsl")
        prefix = roots[0]
        seen = set()
        size = 0
        for item in z.infolist():
            if item.is_dir() or not item.filename.startswith(prefix):
                continue
            name = item.filename[len(prefix):]
            if not selected(name):
                continue
            if not re.fullmatch(r"[A-Za-z0-9_./ -]+", name) or any(
                    part in ("", ".", "..") or part.endswith((" ", "."))
                    or re.fullmatch(r"CON|PRN|AUX|NUL|(?:COM|LPT)[0-9]", part.split(".")[0], re.I)
                    for part in name.split("/")):
                raise ValueError(f"Invalid pack entry {name!r}")
            if name.casefold() in seen:
                raise ValueError(f"Duplicate entry {name!r}")
            seen.add(name.casefold())
            size += item.file_size
            if size > 96 * 1024**2 or len(seen) > 2000:
                raise ValueError("Unexpectedly large source archive")
            yield name, z.read(item)


def source_hash(files):
    digest = sha256()
    for name, data in sorted(files):
        digest.update(name.encode("ascii") + b"\0" + sha256(data).digest())
    return digest.hexdigest()


def build(source, out):
    if source.resolve() == out.resolve():
        raise ValueError("Choose a separate output path")
    files = list(read_source(source))
    if source_hash(files) != INPUT_HASH:
        raise ValueError(f"Source files differ from Eclipse {UPSTREAM}. Use the pinned GitHub ZIP.")
    out.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix="eclipse-build-", dir=out.parent) as work:
        root = Path(work) / "pack"
        for name, data in files:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            if name.startswith("shaders/") and path.suffix != ".png":
                text = data.decode("utf-8").replace("\r\n", "\n")
                data = adapt(name.removeprefix("shaders/"), text).encode("utf-8")
            path.write_bytes(data)
        required = NOTICES | {"shaders/shaders.properties", "shaders/lib/res_params.glsl",
                              "shaders/dimensions/final.fsh", "shaders/lang/en_us.lang",
                              "shaders/texture/noises.png", "shaders/texture/blueNoise.png"}
        for name in required:
            if not (root / name).is_file():
                raise ValueError(f"Missing {name}. Use the full Eclipse source archive, revision {UPSTREAM}.")
        horizon_grass.patch(root / "shaders")
        horizon_lightning.patch(root / "shaders")
        horizon_items.patch(root / "shaders")
        horizon_materials.patch(root / "shaders")
        (root / "HORIZON.txt").write_bytes(
            (f"Eclipse for Horizon - Fidelity {VERSION}\n"
             "Eclipse by Merlin1809, based on Bliss by X0nk and Chocapic13's Shaders.\n"
             f"Source: https://github.com/Merlin1809/Eclipse-Shader/tree/{UPSTREAM}\n"
             "Install this ZIP intact in the Horizon shaderpacks directory.\n"
             "On Windows the default is %APPDATA%\\horizon\\shaderpacks.\n"
             "Open Options > Video Settings > Shaders > Shader Packs and select this ZIP.\n"
             "Horizon Fidelity uses full-resolution volumetrics. Horizon Balanced uses half resolution.\n"
             "Enable Procedural Grass in the shader settings with the grass resource pack disabled.\n"
             "The adapter uses voxel contacts for waves, terrain programs for grass and an estimate\n"
             "of visible strike positions for lightning shadows. Off-screen flashes can be diffuse.\n"
             "See CREDITS.txt and LICENSE.md for upstream rights and attribution.\n").encode()
        )
        staged = Path(work) / "staged.zip"
        with ZipFile(staged, "w") as z:
            for path in sorted(root.rglob("*"), key=lambda f: f.as_posix()):
                if path.is_file():
                    entry = ZipInfo(path.relative_to(root).as_posix(), (2026, 1, 1, 0, 0, 0))
                    entry.create_system = 3
                    entry.external_attr = 0o100644 << 16
                    z.writestr(entry, path.read_bytes(), compress_type=ZIP_DEFLATED, compresslevel=6)
        staged.replace(out)
    print(f"{sha256(out.read_bytes()).hexdigest()}  {out.name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Path to the original Eclipse source ZIP")
    parser.add_argument("--out", type=Path, default=Path(ARCHIVE))
    args = parser.parse_args()
    build(args.source, args.out)
