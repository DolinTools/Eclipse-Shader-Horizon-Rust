"""Regression tests for the Eclipse adapter. The optional fixture is a stock ZIP."""
import contextlib
import io
import os
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

import build_fidelity as builder

SOURCE = os.getenv("ECLIPSE_SOURCE_ZIP")


def archive(entries):
    data = io.BytesIO()
    with ZipFile(data, "w") as z:
        for name in entries:
            z.writestr("Eclipse-source/" + name, b"fixture")
    return data


class InputTests(unittest.TestCase):
    def test_settings_are_exact(self):
        source = "// #define FOG\n#define FOG_INTENSITY 4 // [2 4]\n"
        result = builder.setting(source, "FOG", True)
        self.assertEqual(result, source[3:])
        result = builder.setting(result, "FOG_INTENSITY", "2")
        self.assertIn("#define FOG_INTENSITY 2 // [2 4]", result)
        self.assertTrue(builder.setting(result, "FOG", False).startswith("// #define FOG\n"))
        with self.assertRaises(ValueError):
            builder.setting(source + source, "FOG", True)
        with self.assertRaises(ValueError):
            builder.setting(source, "FOG_SIZE", 1)

    def test_only_runtime_inputs_and_notices(self):
        keep = ["CREDITS.txt", "LICENSE.md", "shaders/lib/settings.glsl",
                "shaders/lang/en_us.lang", "shaders/texture/noises.png"]
        extras = ["shaders/lang/de_de.lang", "shaders/tools.txt", "shaders/cache/cache.json",
                  "shaders/lib/run.bat", "shaders/world0/gbuffers_terrain.gsh",
                  "shaders/world0/gbuffers_terrain.tcs", ".git/config", "notes.md"]
        self.assertEqual([n for n, _ in builder.read_source(archive(keep + extras))], keep)

    def test_bad_portable_paths(self):
        for name in ("../dest.glsl", "a//b.glsl", "AUX.png", "con.txt.png", "test . /v.fsh",
                     r"..\foo.glsl", ". /bad.glsl", "c:x.fsh", "SETTINGS.glsl"):
            data = archive(["shaders/lib/settings.glsl", "shaders/lib/" + name])
            with self.subTest(name=name), self.assertRaises(ValueError):
                list(builder.read_source(data))

    def test_stale_input_leaves_existing_pack_intact(self):
        with tempfile.TemporaryDirectory() as tmp:
            source, out = Path(tmp) / "source.zip", Path(tmp) / "out.zip"
            source.write_bytes(archive(["shaders/lib/settings.glsl"]).getvalue())
            out.write_bytes(b"previous pack")
            with self.assertRaises(ValueError):
                builder.build(source, out)
            self.assertEqual(out.read_bytes(), b"previous pack")
            with self.assertRaises(ValueError):
                builder.build(source, source)

    def test_hash_ignores_zip_metadata_and_order(self):
        members = [("a", b"1"), ("b", b"2")]
        self.assertEqual(builder.source_hash(members), builder.source_hash(members[::-1]))
        self.assertNotEqual(builder.source_hash(members), builder.source_hash([("a", b"1b2")]))


@unittest.skipUnless(SOURCE, "Set ECLIPSE_SOURCE_ZIP to run end-to-end packaging checks")
class PackagingTests(unittest.TestCase):
    def test_build_and_rebuild(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            source = Path(SOURCE)
            out = Path(tmp) / builder.ARCHIVE
            builder.build(source, out)
            first = out.read_bytes()
            builder.build(source, out)
            self.assertEqual(first, out.read_bytes())
            with ZipFile(out) as z:
                self.assertIsNone(z.testzip())
                names = z.namelist()
                self.assertEqual(len(names), len(set(n.lower() for n in names)))
                self.assertIn("HORIZON.txt", names)
                self.assertIn("shaders/world0/begin_a.csh", names)
                self.assertIn("shaders/lib/horizon_grass_vertex.glsl", names)
                self.assertIn("shaders/lib/horizon_grass_fragment.glsl", names)
                self.assertIn("shaders/lib/horizon_materials.glsl", names)
                self.assertIn("shaders/lib/horizon_items.glsl", names)
                self.assertIn("shaders/lib/horizon_flash_probe.glsl", names)
                self.assertEqual([n for n in names if n.endswith(".lang")], ["shaders/lang/en_us.lang"])
                self.assertFalse(any(n.endswith((".tcs", ".tes", ".gsh")) for n in names))
                for dim in ("world0", "world-1", "world1"):
                    self.assertIn(f"shaders/{dim}/final.fsh", names)
                settings = z.read("shaders/lib/settings.glsl").decode()
                self.assertIn("const int shadowMapResolution = 3172;", settings)
                self.assertIn("#define FISHEYE_EFFECT", settings)
                self.assertIn("#define ECLIPSE_TEXTURE_FILTER 1", settings)
                self.assertNotIn("#define IS_IRIS", settings)
                props = z.read("shaders/shaders.properties").decode()
                for name in ("HORIZON_FIDELITY", "HORIZON_BALANCED"):
                    self.assertIn(f"profile.{name} =", props)
                self.assertIn("bufferObject.4 = 11264", props)
                self.assertIn("VANILLA_CHUNK_FADING ECLIPSE_TEXTURE_FILTER", props)
                self.assertIn("VL_RENDER_SCALE:0.5 profile.HORIZON_FIDELITY", props)
                ssbo = z.read("shaders/lib/SSBOs.glsl").decode()
                self.assertIn("uint horizonSprites[2048]", ssbo)
                self.assertIn("uvec2 horizonItems[256]", ssbo)
                terrain = "#define ECLIPSE_HORIZON_TERRAIN"
                for dim in ("world0", "world-1", "world1"):
                    for program in ("gbuffers_terrain", "gbuffers_terrain_cutout", "gbuffers_water",
                                    "gbuffers_hand", "gbuffers_entities", "gbuffers_block"):
                        for stage in ("vsh", "fsh"):
                            path = f"shaders/{dim}/{program}.{stage}"
                            if path not in names:
                                continue
                            enabled = program in ("gbuffers_terrain", "gbuffers_terrain_cutout", "gbuffers_water")
                            self.assertEqual(terrain in z.read(path).decode(), enabled, path)
                for shader in ("all_solid", "all_translucent"):
                    vertex = z.read(f"shaders/dimensions/{shader}.vsh").decode()
                    self.assertEqual(vertex.count("horizonMaterial = eclipseAtlasMaterial("), 1)
                self.assertIn("horizonCaster = eclipseAtlasMaterial(",
                              z.read("shaders/world0/shadow.vsh").decode())
                self.assertNotIn("1.0 / dist;", z.read("shaders/dimensions/final.fsh").decode())
                for name in names:
                    if name.endswith(".png"):
                        continue
                    data = z.read(name).lower()
                    self.assertNotIn(b":\\users\\", data)
                    self.assertNotIn(b":/users/", data)
                    self.assertNotIn(b"\\appdata\\", data)
                    self.assertNotIn(b"const float frametimecounter = 2.0;", data)


if __name__ == "__main__":
    unittest.main()
