"""Analytic camera fixtures verify texture detail, crop, pose and visibility."""

import os
import shutil
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from photo_texture import free_space_mask, make_photo_views, project_photos
from texture import bake_atlas, export_textured_glb


class PhotoTextureTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / "photo.png"
        # A feature narrower than one inference pixel, absent from the fallback.
        photo = np.zeros((128, 128, 3), dtype=np.uint8)
        photo[:, :, 1] = 255
        photo[62:66, 62:66] = [255, 0, 0]
        Image.fromarray(photo).save(self.path)
        self.view = {
            "path": str(self.path),
            "K": np.array([[8, 0, 7.5], [0, 8, 7.5], [0, 0, 1]], dtype=np.float32),
            "world_to_camera": np.eye(4, dtype=np.float32),
            "resized_size": (16, 16),
            "crop_offset": (0, 0),
            "depth": np.full((16, 16), 2, dtype=np.float32),
            "confidence": np.full((16, 16), 3, dtype=np.float32),
        }

    def project(self, points, view=None, normals=None):
        points = np.asarray(points, dtype=np.float32)
        normals = np.tile([0, 0, -1], (len(points), 1)) if normals is None else normals
        fallback = np.tile([0, 0, 1], (len(points), 1))
        return project_photos(points, normals, fallback, [view or self.view])

    def test_free_space_requires_two_views_and_preserves_occluded_geometry(self):
        points = [[0, 0, 1], [0, 0, 2], [0, 0, 3], [20, 0, 1], [0, 0, -1]]
        np.testing.assert_array_equal(
            free_space_mask(points, [self.view, self.view]),
            [True, False, False, False, False],
        )
        self.assertFalse(free_space_mask(points, [self.view]).any())

    def test_agreeing_view_vetoes_carving(self):
        agreeing = dict(self.view, depth=np.ones((16, 16)))
        self.assertFalse(
            free_space_mask([[0, 0, 1]], [self.view, self.view, agreeing]).any()
        )

    def test_silhouettes_and_uncertain_depth_do_not_carve(self):
        depth = self.view["depth"].copy()
        depth[8, 7] = 1  # adjacent thin spoke, just beside projected center
        for view in (
            dict(self.view, depth=depth),
            dict(self.view, confidence=np.ones((16, 16))),
            dict(self.view, depth=np.full((16, 16), np.nan)),
        ):
            self.assertFalse(free_space_mask([[0, 0, 1]], [view, view]).any())

    def test_carving_uses_camera_pose(self):
        transform = np.eye(4, dtype=np.float32)
        transform[0, 3] = -5
        view = dict(self.view, world_to_camera=transform)
        np.testing.assert_array_equal(
            free_space_mask([[5, 0, 1], [0, 0, 1]], [view, view]), [True, False]
        )

    def test_original_detail_survives_and_hidden_points_keep_fallback(self):
        colors, coverage = self.project([[0, 0, 2], [0.5, 0, 2], [0, 0, 3], [0, 0, -2]])
        np.testing.assert_allclose(colors, [[1, 0, 0], [0, 1, 0], [0, 0, 1], [0, 0, 1]])
        self.assertEqual(coverage, 0.5)

    def test_crop_offset_and_pixel_centers(self):
        view = dict(
            self.view,
            crop_offset=(0, 2),
            depth=np.full((12, 16), 2),
            confidence=np.full((12, 16), 3),
        )
        view["K"] = self.view["K"].copy()
        view["K"][1, 2] -= 2
        colors, coverage = self.project([[0, 0, 2]], view)
        np.testing.assert_allclose(colors, [[1, 0, 0]])
        self.assertEqual(coverage, 1)

    def test_camera_pose_is_used(self):
        # Camera translated to x=5; center texel should still see the red mark.
        transform = np.eye(4, dtype=np.float32)
        transform[0, 3] = -5
        colors, coverage = self.project(
            [[5, 0, 2]], dict(self.view, world_to_camera=transform)
        )
        np.testing.assert_allclose(colors, [[1, 0, 0]])
        self.assertEqual(coverage, 1)

    def test_backfaces_low_confidence_and_out_of_frame_are_rejected(self):
        colors, _ = self.project([[0, 0, 2]], normals=[[0, 0, 1]])
        np.testing.assert_allclose(colors, [[0, 0, 1]])
        colors, _ = self.project(
            [[0, 0, 2]], dict(self.view, confidence=np.ones((16, 16)))
        )
        np.testing.assert_allclose(colors, [[0, 0, 1]])
        colors, _ = self.project([[10, 0, 2]])
        np.testing.assert_allclose(colors, [[0, 0, 1]])

    def test_invalid_view_cannot_overwrite_good_view(self):
        hidden = dict(self.view, depth=np.ones((16, 16)))
        colors, coverage = project_photos(
            [[0, 0, 2]], [[0, 0, -1]], [[0, 0, 1]], [self.view, hidden]
        )
        np.testing.assert_allclose(colors, [[1, 0, 0]])
        self.assertEqual(coverage, 1)

    def test_confidence_pixel_boundary_fades_instead_of_stamping_blocks(self):
        Image.new("RGB", (128, 128), (0, 255, 0)).save(self.path)
        confidence = np.full((16, 16), 3, dtype=np.float32)
        confidence[:, :8] = 1
        view = dict(self.view, confidence=confidence)
        # Just either side of the nearest-neighbor boundary at u=7.5.
        colors, coverage = self.project([[-0.0025, 0, 2], [0.0025, 0, 2]], view)
        self.assertEqual(coverage, 1)
        self.assertLess(np.linalg.norm(colors[0] - colors[1]), 0.1)
        self.assertTrue(((colors[:, 1] > 0.4) & (colors[:, 1] < 0.6)).all())

    def test_depth_tolerance_fades_but_rejects_hidden_surface(self):
        Image.new("RGB", (128, 128), (0, 255, 0)).save(self.path)
        colors, _ = self.project([[0, 0, 2.03], [0, 0, 2.06]])
        np.testing.assert_allclose(colors[0], [0, 0.5, 0.5], atol=1e-4)
        np.testing.assert_allclose(colors[1], [0, 0, 1])

    def test_depth_discontinuity_cannot_project_onto_hidden_geometry(self):
        depth = np.full((16, 16), 3, dtype=np.float32)
        depth[:, :8] = 1
        colors, coverage = self.project([[0, 0, 2]], dict(self.view, depth=depth))
        # Bilinear depth alone says z=2, but neither surface is actually there.
        np.testing.assert_allclose(colors, [[0, 0, 1]])
        self.assertEqual(coverage, 0)

    def test_mesh_visibility_removes_depth_grid_patches_but_keeps_occlusion(self):
        Image.new("RGB", (128, 128), (0, 255, 0)).save(self.path)
        # Back plane at z=2, with a small occluder covering its right half.
        vertices = np.array(
            [
                [-1, -1, 2],
                [1, -1, 2],
                [1, 1, 2],
                [-1, 1, 2],
                [0.1, -0.5, 1],
                [0.8, -0.5, 1],
                [0.8, 0.5, 1],
                [0.1, 0.5, 1],
            ],
            dtype=np.float32,
        )
        faces = np.array([[0, 2, 1], [0, 3, 2], [4, 6, 5], [4, 7, 6]])
        view = dict(self.view, confidence=np.ones((16, 16)), depth=np.ones((16, 16)))
        colors, coverage = project_photos(
            [[-0.5, 0, 2], [0.5, 0, 2], [0.3, 0, 1]],
            [[0, 0, -1]] * 3,
            [[0, 0, 1]] * 3,
            [view],
            mesh=(vertices, faces),
        )
        np.testing.assert_allclose(colors, [[0, 1, 0], [0, 0, 1], [0, 1, 0]])
        self.assertAlmostEqual(coverage, 2 / 3, places=6)

    def test_exif_orientation_matches_camera_coordinates(self):
        source = np.zeros((128, 64, 3), dtype=np.uint8)
        source[:64] = [255, 0, 0]
        source[64:] = [0, 255, 0]
        photo = Image.fromarray(source)
        exif = photo.getexif()
        exif[274] = 6
        photo.save(self.path, exif=exif)
        view = dict(
            self.view,
            resized_size=(16, 8),
            depth=np.full((8, 16), 2),
            confidence=np.full((8, 16), 3),
        )
        view["K"] = self.view["K"].copy()
        view["K"][1, 2] = 3.5
        colors, _ = self.project([[-0.5, 0, 2], [0.5, 0, 2]], view)
        np.testing.assert_allclose(colors, [[0, 1, 0], [1, 0, 0]])

    @unittest.skipUnless(
        os.environ.get("BLENDER_BIN") or shutil.which("blender"),
        "Blender not available",
    )
    def test_projected_texture_survives_glb_export(self):
        import trimesh

        source = np.array([[-1, -1, 2], [1, -1, 2], [1, 1, 2], [-1, 1, 2]], dtype=float)
        faces = np.array([[0, 2, 1], [0, 3, 2]])
        dense = {
            "vertices": source,
            "triangles": faces,
            "colours": np.tile([0.0, 0.0, 1.0], (4, 1)),
            "projection_vertices": source,
        }
        output = Path(self.directory.name) / "projected.glb"
        export_textured_glb(
            source,
            faces,
            dense,
            output,
            Path(self.directory.name),
            photo_views=[self.view],
        )
        mesh = trimesh.load(output, force="mesh", process=False)
        atlas = np.asarray(mesh.visual.material.baseColorTexture)
        self.assertEqual(atlas.shape[:2], (1024, 1024))
        self.assertTrue(
            ((atlas[:, :, 0] > 240) & (atlas[:, :, 1] < 15)).any(),
            "Original red detail was lost",
        )
        self.assertTrue(
            ((atlas[:, :, 1] > 240) & (atlas[:, :, 0] < 15)).any(),
            "Original green background was lost",
        )

    def test_metadata_handles_square_crop_and_portrait_rounding(self):
        for dimensions, expected, resized, offset in [
            ((1000, 1000), (384, 512), (512, 512), (0, 64)),
            ((1000, 1500), (512, 336), (341, 512), (2, 0)),
        ]:
            with self.subTest(dimensions=dimensions):
                Image.new("RGB", dimensions).save(self.path)
                views = make_photo_views(
                    [self.path],
                    [self.path],
                    [np.zeros((*expected, 3))],
                    [self.view["K"]],
                    [np.eye(4)],
                    [np.ones(expected)],
                    [np.ones(expected)],
                    512,
                )
                self.assertEqual(views[0]["resized_size"], resized)
                self.assertEqual(views[0]["crop_offset"], offset)

    def test_atlas_uses_reconstruction_coordinates_after_game_transform(self):
        source = np.array([[-1, -1, 2], [1, -1, 2], [1, 1, 2], [-1, 1, 2]], dtype=float)
        faces = np.array([[0, 2, 1], [0, 3, 2]])
        uv = np.array([[0, 0], [1, 0], [1, 1], [0, 1]], dtype=float)
        # A nontrivial rigid transform must not change photo projection.
        displayed = source[:, [2, 1, 0]] * [1, 1, -1] + [4, 3, 2]
        dense = {
            "vertices": displayed,
            "triangles": faces,
            "colours": np.tile([0.0, 0.0, 1.0], (4, 1)),
        }
        atlas, _ = bake_atlas(
            displayed,
            faces,
            uv,
            dense,
            size=128,
            photo_views=[self.view],
            projection_vertices=source,
        )
        np.testing.assert_array_equal(atlas[64, 64], [255, 0, 0])
        np.testing.assert_array_equal(atlas[32, 32], [0, 255, 0])


if __name__ == "__main__":
    unittest.main()
