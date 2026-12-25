"""The shader inventory finds what the player loads, and notices a package without it."""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import shader_inventory  # noqa: E402


class ShaderInventory(unittest.TestCase):
    def setUp(self):
        self.lists = shader_inventory.inventory()
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.stage = Path(self.folder.name)
        for name in self.lists["required"]:
            (self.stage / Path(name).name).write_bytes(b"DXBC")

    def test_covers_shaders_the_hand_lists_missed(self):
        for name in ("motion_blur_cs", "m2_motion_vs", "m2_motion_ps", "m2_sky_motion_ps", "neural_nrc_infer_cs", "m8_spout_blit"):
            self.assertIn(f"assets/shaders/{name}.cso", self.lists["required"])

    def test_complete_stage_passes(self):
        self.assertEqual(shader_inventory.check(self.stage, self.lists), [])

    def test_each_missing_shader_is_named(self):
        for name in self.lists["required"]:
            path = self.stage / Path(name).name
            path.unlink()
            self.assertEqual(shader_inventory.check(self.stage, self.lists), [f"Missing or empty shader: {name}"])
            path.write_bytes(b"DXBC")

    def test_empty_and_unknown_shaders_fail(self):
        (self.stage / "m2_mesh_ps.cso").write_bytes(b"")
        (self.stage / "left_over_ps.cso").write_bytes(b"DXBC")
        self.assertEqual(shader_inventory.check(self.stage, self.lists),
                         ["Missing or empty shader: assets/shaders/m2_mesh_ps.cso",
                          "Shader nothing loads: assets/shaders/left_over_ps.cso"])


if __name__ == "__main__":
    unittest.main()
