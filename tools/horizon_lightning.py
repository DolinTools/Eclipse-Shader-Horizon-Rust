"""Connect Eclipse's lightning lighting and shadows to Horizon's real sky flashes."""
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "fidelity" / "lib"


def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Unexpected Eclipse lightning source near {old!r}")
    return text.replace(old, new, 1)


def patch(folder: Path):
    """Patch only the generated shader directory. The upstream archive stays intact."""
    def read(name):
        return (folder / name).read_text(encoding="utf-8")

    def write(name, text):
        (folder / name).write_bytes(text.encode("utf-8"))

    def source(name):
        return (LIB / f"horizon_flash_{name}.glsl").read_text(encoding="utf-8")

    # Buffer 4 already reserves 1024 bytes. The additional three vec4s are
    # shared by begin, shadow, deferred and the lighting passes.
    write("lib/SSBOs.glsl", replace(read("lib/SSBOs.glsl"), "vec2 rodExposureDepthSSBO;",
                                   """vec2 rodExposureDepthSSBO;

    vec4 horizonSkySSBO;  // Unflashed sky RGB, 0 = reset, 1 = normal, 2 = flash
    vec4 horizonBoltSSBO; // Camera-relative position, w = 1 when located
    vec4 horizonFootSSBO; // Pending UV (1) or depth-refined position (2)"""))
    for name in ("color", "probe", "depth"):
        write(f"lib/horizon_flash_{name}.glsl", source(name))

    # Horizon runs begin, begin_a, ... in order before drawing the shadow map.
    original = read("world0/begin.csh")
    if (folder / "world0/begin_a.csh").exists():
        raise ValueError("Eclipse already has a second begin pass")
    write("world0/begin_a.csh", original)
    write("world0/begin.csh", replace(original, '/dimensions/begin.csh', '/lib/horizon_flash_probe.glsl'))
    write("dimensions/deferred.csh", replace(read("dimensions/deferred.csh"), "void main() {",
                                             """#ifdef OVERWORLD_SHADER
#include "/lib/horizon_flash_depth.glsl"
#endif

void main() {
    #ifdef OVERWORLD_SHADER
        horizonRefineBolt();
    #endif"""))

    # The Iris uniform and the static OptiFine sky-color heuristic do not
    # carry a position in Horizon. Never fabricate a camera-centered source.
    name = "shaders.properties"
    text = read(name)
    start = text.index("#ifdef LIGHTNING_FLASH")
    end = text.index("\n", text.index("uniform.vec3.lightningEffect =", start))
    write(name, text[:start] + "# Sky flashes are measured in world0/begin.csh." + text[end:])
    name = "lib/settings.glsl"
    text = read(name)
    marker, = (line for line in text.splitlines() if line.startswith("#define LIGHTNING_FLASH "))
    write(name, replace(text, marker, "#define LIGHTNING_FLASH // Use the game's sky flash signal."))
    name = "lang/en_us.lang"
    text = replace(read(name), "Makes lightning cast shadows. Replaces moon and/or sun shadows while lightning is active.",
                   "A visible strike can replace moon or sun shadows during a flash. "
                   "Horizon estimates its direction from the base of the bolt.")
    text += "\noption.LIGHTNING_FLASH = Lightning Flashes\n"
    text += ("option.LIGHTNING_FLASH.comment = Respond to actual sky flashes. If the strike cannot be located, "
             "only the ambient light changes. Respects Hide Lightning Flashes.\n")
    write(name, text)
    name = "lib/lightning_stuff.glsl"
    text = read(name)
    write(name, """#define lightningBoltPosition horizonBoltSSBO
#define lightningEffect (vec3(77.0, 153.0, 255.0) * (3.145 * horizonBoltSSBO.w))

""" + text[text.index("vec3 Iris_Lightningflash("):])
    for name in ("begin.csh", "all_particles.fsh", "DH_translucent.fsh", "composite4.fsh"):
        path = "dimensions/" + name
        text = replace(read(path), "uniform vec4 lightningBoltPosition;", "#define lightningBoltPosition horizonBoltSSBO")
        if name == "begin.csh":
            text = replace(text, "if (lightningBoltPosition.w > 0.0) {",
                           "if (horizonBoltSSBO.w > 0.0 && (sunElevation < 0.0 || LIGHTNING_SHADOWS > 1)) {")
            text = replace(text, """vec4 lightningBoltPosition= lightningBoltPosition;
                lightningBoltPosition.y = max(lightningBoltPosition.y, cameraPosition.y);
                customMoonVecSSBO = normalize(lightningBoltPosition.xyz);""",
                           """vec3 direction = horizonBoltSSBO.xyz;
                direction.y = max(max(direction.y, cameraPosition.y), 1.0);
                customMoonVecSSBO = normalize(direction);""")
        write(path, text)

    # Preserve Eclipse's original moon for the sky and use the projected
    # light for shading only when the shadow mode selects it.
    for name in ("composite1.vsh", "composite3.vsh", "all_translucent.vsh"):
        path = "dimensions/" + name
        text = read(path)
        marker, = (line for line in text.splitlines() if line.strip().startswith("WsunVec = mix(WmoonVec,"))
        write(path, replace(text, marker, marker + """
        #if defined OVERWORLD_SHADER && defined CUSTOM_MOON_ROTATION && LIGHTNING_SHADOWS > 0
            if (horizonBoltSSBO.w > 0.0 && (sunElevation < 0.0 || LIGHTNING_SHADOWS > 1))
                WsunVec = customMoonVecSSBO;
        #endif"""))

    name = "dimensions/composite.fsh"
    text = replace(read(name), "uniform sampler2D colortex1;", """#ifdef OVERWORLD_SHADER
uniform sampler2D colortex0;
#include "/lib/horizon_flash_color.glsl"
#endif
uniform sampler2D colortex1;""")
    marker = "vec3 viewPos = toScreenSpace_DH(texcoord/RENDER_SCALE - TAA_Offset*texelSize*0.5, z, DH_depth1);"
    write(name, replace(text, marker, marker + "\n" + source("composite")))

    name = "dimensions/composite1.fsh"
    text = read(name).replace("uniform vec3 lightningEffect;", "")
    text = replace(text, '#include "/lib/lightning_stuff.glsl"', """#include "/lib/lightning_stuff.glsl"
    vec3 horizonFlashAmbient = max(vec3(0.8, 0.8, 1.0) - horizonSkySSBO.rgb, vec3(0.0)) * 0.04;""")
    marker = "AmbientLightColor = averageSkyCol_CloudsSSBO / 900.0;"
    text = replace(text, marker, marker + """
            if (horizonSkySSBO.w > 1.5 && horizonBoltSSBO.w == 0.0)
                AmbientLightColor += horizonFlashAmbient;""")
    marker = "if(translucentMasks > 0.0 && !hand){"
    text = replace(text, marker, """#ifdef OVERWORLD_SHADER
    if (horizonSkySSBO.w > 1.5 && !hand) {
        if (isSky) gl_FragData[0].rgb += horizonFlashAmbient;
        if (horizonBoltSSBO.w > 0.0) {
            float mask = texelFetch(colortex14, ivec2(gl_FragCoord.xy), 0).a;
            gl_FragData[0].rgb += 5.0 * vec3(1.0, 2.2, 6.5) * mask;
        }
    }
    #endif
    """ + marker)
    write(name, text)
    name = "dimensions/composite4.fsh"
    marker = "bool isLightning = false;"
    write(name, replace(read(name), marker, marker + """
  #ifdef OVERWORLD_SHADER
    // Eclipse's cloud layer is behind a nearby bolt.
    if (horizonBoltSSBO.w > 0.0)
        isLightning = texelFetch(colortex14, ivec2(gl_FragCoord.xy), 0).a > 0.0;
  #endif"""))
