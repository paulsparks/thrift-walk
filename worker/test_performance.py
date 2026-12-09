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
        modules = {
            "dust3r.utils.device": SimpleNamespace(to_numpy=lambda value: value),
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
                scene.get_dense_pts3d.assert_called_with(
                    clean_depth=True, subsample=stride
                )

    def test_unsupported_stride_is_rejected(self):
        with patch.dict(os.environ, {"SCAN_SUBSAMPLE": "3"}):
            with self.assertRaisesRegex(ValueError, "SCAN_SUBSAMPLE"):
                pipeline.reconstruction_subsample()


class TimingTests(unittest.TestCase):
    def test_failure_is_logged_without_swallowing_error(self):
        with self.assertLogs("pipeline", level="INFO") as logs:
            with self.assertRaisesRegex(ValueError, "broken"):
                with diagnostics.stage("example"):
                    raise ValueError("broken")
        self.assertIn('"outcome": "error"', logs.output[0])
        self.assertIn('"wall_seconds":', logs.output[0])
        self.assertIn('"cpu_seconds":', logs.output[0])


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
