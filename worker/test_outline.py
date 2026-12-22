"""Checks of the outline step that need neither BiRefNet nor a GPU."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image

import outline

SIDE = outline.INPUT_SIDE


def _view(path, rows=384, columns=512, resized=(512, 384), offset=(0, 0)):
    return {
        "path": str(path),
        "depth": np.zeros((rows, columns), dtype=np.float32),
        "resized_size": resized,
        "crop_offset": offset,
    }


def _square(left=0.25, right=0.75):
    """A model outline with a band of item from `left` to `right`."""
    picture = np.zeros((SIDE, SIDE), dtype=np.float32)
    picture[:, int(left * SIDE) : int(right * SIDE)] = 1.0
    return picture


class OutlineTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        # Red on the left, blue on the right, with a green stripe down the
        # left edge.
        pixels = np.zeros((600, 800, 3), dtype=np.uint8)
        pixels[:, :400] = (255, 0, 0)
        pixels[:, 400:] = (0, 0, 255)
        pixels[:, :25] = (0, 255, 0)
        self.photo = self.folder / "photo.png"
        Image.fromarray(pixels).save(self.photo)
        self.views = [_view(self.photo) for _ in range(4)]

    def test_the_model_gets_the_whole_of_what_mast3r_saw(self):
        picture = outline.model_input(_view(self.photo))
        self.assertEqual(picture.shape, (SIDE, SIDE, 3))
        self.assertEqual(picture.dtype, np.uint8)
        self.assertEqual(tuple(picture[500, 5]), (0, 255, 0))
        self.assertEqual(tuple(picture[500, 300]), (255, 0, 0))
        self.assertEqual(tuple(picture[500, 700]), (0, 0, 255))

    def test_the_model_does_not_get_what_mast3r_cropped_away(self):
        # MASt3R dropped 16 of its 512 columns on each side: the stripe is gone.
        cropped = _view(self.photo, columns=480, offset=(16, 0))
        picture = outline.model_input(cropped)
        self.assertEqual(tuple(picture[500, 5]), (255, 0, 0))
        # The colour change sits in the middle of the cropped picture too.
        self.assertEqual(tuple(picture[500, SIDE // 2 - 8]), (255, 0, 0))
        self.assertEqual(tuple(picture[500, SIDE // 2 + 8]), (0, 0, 255))

    def test_an_outline_lands_on_the_depth_map_grid(self):
        mask = outline.to_mask(_square(0.25, 0.75), (384, 480))
        self.assertEqual(mask.shape, (384, 480))
        self.assertEqual(mask.dtype, np.float32)
        self.assertTrue((mask[:, 130:350] == 1).all())
        self.assertTrue((mask[:, :110] == 0).all())
        self.assertTrue((mask[:, 370:] == 0).all())
        self.assertAlmostEqual(float(mask.mean()), 0.5, delta=0.01)

    def test_every_photo_gets_its_outline(self):
        def run(pictures, work, device):
            self.assertEqual(pictures.shape, (4, SIDE, SIDE, 3))
            self.assertEqual(device, "cpu")
            return np.stack([_square(0.1 * n, 0.1 * n + 0.3) for n in range(4)])

        count = outline.add_outlines(self.views, self.folder / "work", "cpu", run)
        self.assertEqual(count, 4)
        for n, view in enumerate(self.views):
            self.assertEqual(view["mask"].shape, view["depth"].shape)
            inside = np.where(view["mask"][0] >= 0.5)[0]
            self.assertAlmostEqual(inside.min() / 512, 0.1 * n, delta=0.01)

    def test_a_photo_where_nothing_or_everything_is_outlined_goes_without(self):
        def run(pictures, work, device):
            found = [_square() for _ in pictures]
            found[1] = np.zeros((SIDE, SIDE), dtype=np.float32)
            found[2] = np.ones((SIDE, SIDE), dtype=np.float32)
            return np.stack(found)

        views = [_view(self.photo) for _ in range(5)]
        self.assertEqual(outline.add_outlines(views, self.folder, "cpu", run), 3)
        self.assertEqual(
            ["mask" in view for view in views], [True, False, False, True, True]
        )

    def test_too_few_outlines_are_not_used_at_all(self):
        def run(pictures, work, device):
            found = np.zeros((len(pictures), SIDE, SIDE), dtype=np.float32)
            found[:2] = _square()
            return found

        with self.assertLogs("pipeline", level="WARNING"):
            count = outline.add_outlines(self.views, self.folder, "cpu", run)
        self.assertEqual(count, 0)
        self.assertFalse(any("mask" in view for view in self.views))

    def test_a_scan_carries_on_when_the_model_fails(self):
        failures = [
            RuntimeError("BiRefNet is not installed"),
            subprocess.CalledProcessError(1, "outline_model.py"),
            subprocess.TimeoutExpired("outline_model.py", 1),
            OSError("no such file"),
        ]
        for failure in failures:

            def run(pictures, work, device, failure=failure):
                raise failure

            with self.assertLogs("pipeline", level="WARNING"):
                count = outline.add_outlines(self.views, self.folder, "cpu", run)
            self.assertEqual(count, 0)
            self.assertFalse(any("mask" in view for view in self.views))

    def test_a_hung_model_leaves_time_to_finish_the_scan(self):
        from run_worker import EXECUTION_TIMEOUT_SECONDS

        self.assertLess(outline.TIMEOUT, EXECUTION_TIMEOUT_SECONDS / 2)

    def test_a_missing_birefnet_clone_is_named(self):
        with mock.patch.object(outline, "OUTLINE_DIR", self.folder / "nowhere"):
            with self.assertRaisesRegex(RuntimeError, "git submodule update"):
                outline.run_model(np.zeros((1, 8, 8, 3), np.uint8), self.folder, "cpu")

    def test_outlines_of_the_wrong_size_are_refused(self):
        clone = self.folder / "clone"
        (clone / "models").mkdir(parents=True)
        (clone / "models" / "birefnet.py").touch()

        def fake_model(command, check, timeout):
            self.assertEqual(command[2:5], [str(clone), "weights.safetensors", "cpu"])
            np.save(command[-1], np.zeros((1, 4, 4), dtype=np.float16))

        with (
            mock.patch.object(outline, "OUTLINE_DIR", clone),
            mock.patch.dict(
                os.environ, {"SCAN_OUTLINE_MODEL_PATH": "weights.safetensors"}
            ),
            mock.patch.object(outline.subprocess, "run", fake_model),
        ):
            with self.assertRaisesRegex(ValueError, "wrong size"):
                outline.run_model(np.zeros((1, 8, 8, 3), np.uint8), self.folder, "cpu")

    def test_the_weights_setting_may_name_a_folder_or_a_file(self):
        with mock.patch.dict(os.environ, {"SCAN_OUTLINE_MODEL_PATH": str(self.folder)}):
            self.assertEqual(outline._weights(), self.folder / "model.safetensors")
        named = str(self.folder / "other.safetensors")
        with mock.patch.dict(os.environ, {"SCAN_OUTLINE_MODEL_PATH": named}):
            self.assertEqual(outline._weights(), Path(named))

    def test_outlines_can_be_switched_off(self):
        with mock.patch.dict(os.environ, {"SCAN_OUTLINES": "0"}):
            self.assertFalse(outline.enabled())
        with mock.patch.dict(os.environ, {"SCAN_OUTLINES": "1"}):
            self.assertTrue(outline.enabled())
        with mock.patch.dict(os.environ):
            os.environ.pop("SCAN_OUTLINES", None)
            self.assertTrue(outline.enabled())


if __name__ == "__main__":
    unittest.main()
