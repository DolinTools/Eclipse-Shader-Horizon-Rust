"""Regression tests for the dropped-item adapter, without the Eclipse ZIP."""
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

import horizon_items


SSBO = '#include "/lib/SSBOs.glsl"'
WRITER = '#include "/lib/voxel_write.glsl"'
ITEMS = '#include "/lib/horizon_items.glsl"'
FIXTURES = {
    "entity.properties": "entity.1607=item_frame item_display",
    "shaders.properties": "bufferObject.4 = 1024",
    "lib/SSBOs.glsl": "vec2 rodExposureDepthSSBO;\nvec4 horizonSkySSBO;",
    "dimensions/setup.csh": "void main() {\nif (blockId >= 2048) return;\n}",
    "dimensions/all_solid.vsh": "void main() {}",
    "world0/shadow.vsh": WRITER,
    "world0/shadow_entities.vsh": f"{SSBO}\nin vec4 mc_midTexCoord;\n{WRITER}",
    "world1/shadow.vsh": f"{SSBO}\n{WRITER}",
    "world-1/shadow.vsh": WRITER,
    "lib/voxel_write.glsl": """#if defined LPV_ENTITY_LIGHTS && !defined COLORWHEEL
if (currentRenderedItemId > 100 && currentRenderedItemId < 276) {
    voxelId = uint(currentRenderedItemId);
    voxelId += 2000u;
}
#endif
#if WATER_INTERACTION == 2
if (currentRenderedItemId > 0) {}
#endif""",
}


class ItemAdapterTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for name, source in FIXTURES.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(source, encoding="utf-8")

    def read(self, name):
        return (self.root / name).read_text(encoding="utf-8")

    def test_item_ids_and_shadow_stages(self):
        horizon_items.patch(self.root)
        entity = re.search(r"entity\.(\d+)=minecraft:item$", self.read("entity.properties"))
        self.assertIsNotNone(entity)
        voxel = self.read("lib/voxel_write.glsl")
        self.assertIn(f"renderStage == MC_RENDER_STAGE_ENTITIES && entityId == {entity[1]}", voxel)
        self.assertIn("voxelId = uint(voxelItemId);\n    voxelId += 2000u;", voxel)
        self.assertIn("if (currentRenderedItemId > 0) {}", voxel)
        self.assertEqual(self.read("world0/shadow.vsh"), WRITER)
        for stage in ("world0/shadow_entities.vsh", "world1/shadow.vsh", "world-1/shadow.vsh"):
            with self.subTest(stage=stage):
                text = self.read(stage)
                self.assertEqual(text.count(SSBO), 1)
                self.assertEqual(text.count("in vec4 mc_midTexCoord;"), 1)
                self.assertLess(text.index(ITEMS), text.index(WRITER))
                for flag in ("IS_LPV_ENABLED", "LPV_ENTITY_LIGHTS", "RENDER_ENTITY_SHADOWS"):
                    self.assertIn(f"defined {flag}", text)
        hand = self.read("dimensions/all_solid.vsh")
        self.assertIn("#if defined HAND &&", hand)
        self.assertIn("currentRenderedItemId > 100 && currentRenderedItemId < 276", hand)

    def test_buffer_capacity_and_reproducible_include(self):
        lib = self.root / "adapter"
        lib.mkdir()
        (lib / "horizon_items.glsl").write_bytes(b"// test\r\n// second line\r\n")
        with patch.object(horizon_items, "LIB", lib):
            horizon_items.patch(self.root)
        self.assertEqual((self.root / "lib/horizon_items.glsl").read_bytes(), b"// test\n// second line\n")
        size = int(self.read("shaders.properties").split("=")[1])
        count = int(re.search(r"uvec2 horizonItems\[(\d+)\]", self.read("lib/SSBOs.glsl"))[1])
        self.assertGreaterEqual(size, 1024 + count * 8)
        self.assertIn(f"blockId < {count}", self.read("dimensions/setup.csh"))
        self.assertIn("vec4 horizonSkySSBO;", self.read("lib/SSBOs.glsl"))

    def test_ambiguous_source_is_rejected(self):
        (self.root / "world1/shadow.vsh").write_text(WRITER + "\n" + WRITER, encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "world1/shadow.vsh"):
            horizon_items.patch(self.root)


if __name__ == "__main__":
    unittest.main()
