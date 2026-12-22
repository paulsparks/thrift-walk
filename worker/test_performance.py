"""CPU-only coverage for GPU selection, timings and dense reconstruction wiring."""

import importlib.util
import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import numpy as np

import diagnostics
import pipeline


class PreviewDeviceTests(unittest.TestCase):
    def setUp(self):
        self.bpy = MagicMock()
        spec = importlib.util.spec_from_file_location(
            "preview_renderer_test", Path(__file__).with_name("render_preview.py")
        )
        self.renderer = importlib.util.module_from_spec(spec)
        with patch.dict("sys.modules", {"bpy": self.bpy, "mathutils": MagicMock()}):
            spec.loader.exec_module(self.renderer)
        self.preferences = self.bpy.context.preferences.addons["cycles"].preferences
        self.scene = SimpleNamespace(cycles=SimpleNamespace(device="CPU"))
        self.env = patch.dict(os.environ, {"SCAN_PREVIEW_DEVICE": "AUTO"})
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_prefers_optix_and_disables_cpu(self):
        devices = [
            SimpleNamespace(type=kind, use=False) for kind in ("CPU", "CUDA", "OPTIX")
        ]
        self.preferences.devices = devices
        self.assertEqual(self.renderer.configure_device(self.scene), "OPTIX")
        self.assertEqual(self.scene.cycles.device, "GPU")
        self.assertEqual([d.use for d in devices], [False, False, True])

    def test_cuda_when_optix_has_no_device(self):
        self.preferences.devices = [SimpleNamespace(type="CUDA", use=False)]
        self.assertEqual(self.renderer.configure_device(self.scene), "CUDA")

    def test_no_gpu_falls_back_but_explicit_gpu_fails(self):
        self.preferences.devices = []
        self.assertEqual(self.renderer.configure_device(self.scene), "CPU")
        with patch.dict(os.environ, {"SCAN_PREVIEW_DEVICE": "CUDA"}):
            with self.assertRaisesRegex(RuntimeError, "unavailable"):
                self.renderer.configure_device(self.scene)

    def test_cpu_setting_skips_gpu_discovery(self):
        with patch.dict(os.environ, {"SCAN_PREVIEW_DEVICE": "CPU"}):
            self.assertEqual(self.renderer.configure_device(self.scene), "CPU")
        self.preferences.get_devices.assert_not_called()

    def test_failed_gpu_render_retries_cpu(self):
        self.preferences.devices = [SimpleNamespace(type="CPU", use=False)]
        self.bpy.ops.render.render.side_effect = [RuntimeError("kernel failed"), None]
        self.renderer.render_image(self.scene, "OPTIX")
        self.assertEqual(self.bpy.ops.render.render.call_count, 2)
        self.assertEqual(self.scene.cycles.device, "CPU")
        self.assertTrue(self.preferences.devices[0].use)

    def test_explicit_gpu_failure_is_not_hidden(self):
        self.bpy.ops.render.render.side_effect = RuntimeError("kernel failed")
        with patch.dict(os.environ, {"SCAN_PREVIEW_DEVICE": "CUDA"}):
            with self.assertRaisesRegex(RuntimeError, "kernel failed"):
                self.renderer.render_image(self.scene, "CUDA")
        self.bpy.ops.render.render.assert_called_once()


class ReconstructionSettingsTests(unittest.TestCase):
    def test_same_stride_reaches_alignment_and_dense_extraction(self):
        scene = MagicMock()
        scene.get_dense_pts3d.return_value = (
            [np.ones((1200, 3))],
            None,
            [np.full(1200, 2.0)],
        )
        scene.imgs = [np.ones((1200, 3))]
        scene.get_im_poses.return_value = [np.eye(4)]
        sparse = SimpleNamespace(sparse_global_alignment=MagicMock(return_value=scene))
        clean = MagicMock(return_value=[np.full(1200, 2.0)])
        modules = {
            "dust3r.cloud_opt.base_opt": SimpleNamespace(clean_pointcloud=clean),
            "dust3r.utils.device": SimpleNamespace(to_numpy=lambda value: value),
            "dust3r.utils.geometry": SimpleNamespace(inv=lambda poses: poses),
            "dust3r.utils.image": SimpleNamespace(
                load_images=MagicMock(return_value=[])
            ),
            "mast3r.cloud_opt": SimpleNamespace(sparse_ga=sparse),
            "mast3r.image_pairs": SimpleNamespace(
                make_pairs=MagicMock(return_value=[])
            ),
        }
        for stride in (4, 8):
            with (
                self.subTest(stride=stride),
                tempfile.TemporaryDirectory() as tmp,
                patch.dict(os.environ, {"SCAN_SUBSAMPLE": str(stride)}),
                patch.dict("sys.modules", modules),
                patch.object(pipeline, "load_model"),
                patch.object(pipeline, "check_camera_spread"),
                patch.object(pipeline, "_alignment_progress"),
                patch.object(pipeline, "_fast_matching"),
            ):
                cameras = []
                points, _ = pipeline.reconstruct_point_cloud(
                    ["a", "b", "c"], Path(tmp), "cpu", viewpoints=cameras
                )
                # One camera position per returned point, for the mesher.
                self.assertEqual(cameras[0].shape, points.shape)
                self.assertEqual(
                    sparse.sparse_global_alignment.call_args.kwargs["subsample"], stride
                )
                # The cleaning MASt3R would do is done by the pipeline, which
                # keeps the confidences from before it for the mesher.
                scene.get_dense_pts3d.assert_called_with(
                    clean_depth=False, subsample=stride
                )
                self.assertIs(
                    clean.call_args.args[0], scene.get_dense_pts3d.return_value[2]
                )

    def test_alignment_finds_scipy_distance(self):
        import scipy.cluster.hierarchy as hierarchy
        import scipy.spatial.distance

        before = hierarchy.__dict__.get("distance")
        hierarchy.__dict__.pop("distance", None)
        try:
            # As SciPy 1.18 has it: MASt3R would fail on this name.
            self.assertFalse(hasattr(hierarchy, "distance"))
            pipeline._restore_hierarchy_distance()
            self.assertIs(hierarchy.distance, scipy.spatial.distance)
            square = np.array([[0.0, 1.0], [1.0, 0.0]])
            self.assertEqual(hierarchy.distance.squareform(square).tolist(), [1.0])
        finally:
            hierarchy.__dict__.pop("distance", None)
            if before is not None:
                hierarchy.distance = before

    def test_photos_from_one_side_fail_the_scan(self):
        def looking(degrees):
            # A camera on a circle around the origin, looking at it.
            angle = np.radians(degrees)
            pose = np.eye(4)
            forward = -np.array([np.sin(angle), 0.0, np.cos(angle)])
            right = np.cross([0.0, 1.0, 0.0], forward)
            pose[:3, 0], pose[:3, 1], pose[:3, 2] = right, [0.0, 1.0, 0.0], forward
            pose[:3, 3] = -forward
            return pose

        # All the way round, and a narrow arc: both go on.
        pipeline.check_camera_spread([looking(d) for d in range(0, 360, 40)])
        pipeline.check_camera_spread([looking(d) for d in (0, 8, 16)])
        # Every photo from the same side: the player is told to take them again.
        with self.assertRaisesRegex(RuntimeError, "same side"):
            pipeline.check_camera_spread([looking(d) for d in (0, 2, 4)])

    def test_unsupported_stride_is_rejected(self):
        with patch.dict(os.environ, {"SCAN_SUBSAMPLE": "3"}):
            with self.assertRaisesRegex(ValueError, "SCAN_SUBSAMPLE"):
                pipeline.reconstruction_subsample()


class TimingTests(unittest.TestCase):
    def test_reconstruction_stage_times_the_reconstruction(self):
        # timed() wraps with functools.wraps, which leaves __wrapped__ behind.
        self.assertTrue(hasattr(pipeline.reconstruct_point_cloud, "__wrapped__"))
        self.assertFalse(hasattr(pipeline._restore_hierarchy_distance, "__wrapped__"))

    def test_failure_is_logged_without_swallowing_error(self):
        with self.assertLogs("pipeline", level="INFO") as logs:
            with self.assertRaisesRegex(ValueError, "broken"):
                with diagnostics.stage("example"):
                    raise ValueError("broken")
        self.assertIn('"outcome": "error"', logs.output[0])
        self.assertIn('"wall_seconds":', logs.output[0])
        self.assertIn('"cpu_seconds":', logs.output[0])


class InputTests(unittest.TestCase):
    def test_unreadable_photo_is_named_by_position_not_path(self):
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            good = folder / "01.jpg"
            Image.new("RGB", (8, 8)).save(good)
            broken = folder / "02.jpg"
            broken.write_bytes(b"not a photo")
            with self.assertLogs("pipeline", level="WARNING"):
                with self.assertRaisesRegex(ValueError, "Photo 2 could not be read") as raised:
                    pipeline.prepare_images([good, broken], folder / "work")
            self.assertNotIn(tmp, str(raised.exception))


class ScratchTests(unittest.TestCase):
    def test_each_run_has_its_own_scratch_folder_and_removes_only_that(self):
        with tempfile.TemporaryDirectory() as tmp:
            job = Path(tmp) / "job"
            # Left behind by an earlier run that was killed, or still in use.
            (job / "work").mkdir(parents=True)
            used = []

            def prepare(_paths, work_dir):
                used.append(work_dir.parent)
                self.assertTrue(work_dir.parent.is_dir())
                raise ValueError("stop")

            with patch.object(pipeline, "prepare_images", side_effect=prepare):
                for _ in range(2):
                    with self.assertRaises(ValueError):
                        pipeline.run_pipeline(["a", "b", "c"], job / "model.glb")
            self.assertEqual(len(set(used)), 2)
            self.assertNotIn(job / "work", used)
            self.assertTrue((job / "work").is_dir())
            self.assertFalse(any(folder.exists() for folder in used))


class MeshDetailTests(unittest.TestCase):
    def test_every_rim_is_capped_whatever_its_size(self):
        # A flat square frame has two rims: its opening and its outer edge.
        vertices = np.array(
            [
                [-1, -1, 0],
                [1, -1, 0],
                [1, 1, 0],
                [-1, 1, 0],
                [-0.2, -0.2, 0],
                [0.2, -0.2, 0],
                [0.2, 0.2, 0],
                [-0.2, 0.2, 0],
            ]
        )
        triangles = np.array(
            [[i, (i + 1) % 4, 4 + (i + 1) % 4] for i in range(4)]
            + [[i, 4 + (i + 1) % 4, 4 + i] for i in range(4)]
        )
        colors = np.ones_like(vertices)
        sealed_vertices, sealed, _ = pipeline._close_holes(vertices, triangles, colors)
        self.assertEqual(len(sealed), 16)
        self.assertEqual(pipeline._rim_loops(sealed, len(sealed_vertices)), [])


if __name__ == "__main__":
    unittest.main()
