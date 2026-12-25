"""The shader inventory finds what the player loads, and notices a package without it."""
import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import shader_inventory  # noqa: E402


class ShaderInventory(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.names = shader_inventory.loaded()
        cls.lists = shader_inventory.inventory(names=cls.names)

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.stage = Path(self.folder.name)
        for name in self.lists["required"]:
            (self.stage / Path(name).name).write_bytes(b"DXBC")

    def test_covers_shaders_the_hand_lists_missed(self):
        # Neither of release 2.6.0's two package checks named these.
        for name in ("neural_nrc_infer_cs", "m8_spout_blit"):
            self.assertIn(f"assets/shaders/{name}.cso", self.lists["required"])
            self.assertNotIn(name, shader_inventory.PINNED)

    def test_search_still_finds_every_pinned_shader(self):
        self.assertEqual(shader_inventory.not_found(self.names), [])
        self.assertEqual(len(shader_inventory.PINNED), 47)

    def test_pinned_shaders_stay_required_when_the_search_loses_them(self):
        # As if a later change built these names from pieces, so the search no longer sees them.
        lost = {"froxel_fog_inject_cs", "motion_blur_cs", "neural_nrc_infer_tc_cs"}
        names = self.names - lost
        self.assertEqual(shader_inventory.not_found(names), sorted(lost))
        lists = shader_inventory.inventory(names=names)
        for name in ("froxel_fog_inject_cs", "motion_blur_cs"):
            self.assertIn(f"assets/shaders/{name}.cso", lists["required"])
        self.assertEqual(lists["linalg"], [f"assets/shaders/{name}.cso" for name in sorted(shader_inventory.LINALG)])
        self.assertEqual(lists, self.lists)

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

    def test_a_shader_that_may_be_absent_may_not_be_empty(self):
        self.assertEqual(shader_inventory.check(self.stage, self.lists), [])  # The three SM 6.10 shaders are absent.
        (self.stage / "neural_nrc_infer_tc_cs.cso").write_bytes(b"")
        self.assertEqual(shader_inventory.check(self.stage, self.lists),
                         ["Empty shader: assets/shaders/neural_nrc_infer_tc_cs.cso"])

    def test_a_folder_named_like_a_shader_counts_as_empty(self):
        (self.stage / "m2_mesh_ps.cso").unlink()
        (self.stage / "m2_mesh_ps.cso").mkdir()
        (self.stage / "neural_nrc_infer_tc_cs.cso").mkdir()
        self.assertEqual(shader_inventory.check(self.stage, self.lists),
                         ["Missing or empty shader: assets/shaders/m2_mesh_ps.cso",
                          "Empty shader: assets/shaders/neural_nrc_infer_tc_cs.cso"])

    def test_the_tool_prints_no_list_when_its_search_loses_a_pinned_shader(self):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(shader_inventory, "loaded", return_value=self.names - {"m2_mesh_ps"}), \
                mock.patch.object(sys, "argv", ["shader_inventory.py"]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            self.assertEqual(shader_inventory.main(), 1)
        self.assertEqual(out.getvalue(), "")
        self.assertIn("m2_mesh_ps", err.getvalue())


if __name__ == "__main__":
    unittest.main()
