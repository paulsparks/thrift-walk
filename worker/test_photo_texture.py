"""Analytic camera fixtures verify texture detail, crop, pose and visibility."""

import io
import os
import shutil
import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
from PIL import Image

import diagnostics
import photo_texture
import pipeline
import texture
from photo_texture import (
    _seam_feather,
    make_photo_views,
    photographed_faces,
    project_photos,
)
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

    def two_exposures(self):
        """The same camera twice: a dark photo with a detail, and a bright one."""
        dark = np.full((128, 128, 3), 100, dtype=np.uint8)
        dark[62:66, 62:66] = 160
        Image.fromarray(dark).save(self.path)
        bright = Path(self.directory.name) / "bright.png"
        Image.new("RGB", (128, 128), (200, 200, 200)).save(bright)
        return self.view, dict(self.view, path=str(bright))

    def test_exposure_is_shared_but_detail_comes_from_the_best_photo(self):
        first, second = self.two_exposures()
        points = np.array([[-1, 0, 2], [0, 0, 2]], dtype=np.float32)
        normals, fallback = [[0, 0, -1]] * 2, [[0, 0, 1]] * 2
        colours, coverage = project_photos(points, normals, fallback, [first, second])
        self.assertEqual(coverage, 1)
        # Plain surface: the mean of the two exposures.
        np.testing.assert_allclose(colours[0], [150 / 255] * 3, atol=1 / 255)
        # The detail only the first photo has is still there, on top of it.
        self.assertGreater(colours[1, 0] - colours[0, 0], 0.15)
        alone, _ = project_photos(points, normals, fallback, [first])
        np.testing.assert_allclose(alone[:, 0], [100 / 255, 160 / 255], atol=1e-5)

    def test_change_of_best_photo_does_not_show_as_an_exposure_patch(self):
        first, second = self.two_exposures()
        confidence = self.view["confidence"].copy()
        confidence[:, :8] = 2.0  # the dark photo is half trusted on the left
        colours, _ = project_photos(
            [[-1, 0, 2], [1, 0, 2]],
            [[0, 0, -1]] * 2,
            [[0, 0, 1]] * 2,
            [dict(first, confidence=confidence), second],
        )
        # Left takes its detail from the bright photo, right from the dark
        # one; each is pulled toward the weighted mean of both exposures.
        np.testing.assert_allclose(colours[0], [500 / 3 / 255] * 3, atol=1 / 255)
        np.testing.assert_allclose(colours[1], [150 / 255] * 3, atol=1 / 255)

    def test_photo_whose_own_depth_disagrees_with_the_mesh_is_not_used(self):
        Image.new("RGB", (128, 128), (0, 255, 0)).save(self.path)
        vertices = np.array(
            [[-1, -1, 2], [1, -1, 2], [1, 1, 2], [-1, 1, 2]], dtype=np.float32
        )
        faces = np.array([[0, 2, 1], [0, 3, 2]])

        def colour(depth, confidence):
            view = dict(
                self.view,
                depth=np.full((16, 16), depth, dtype=np.float32),
                confidence=np.full((16, 16), confidence, dtype=np.float32),
            )
            return project_photos(
                [[0, 0, 2]],
                [[0, 0, -1]],
                [[0, 0, 1]],
                [view],
                mesh=(vertices, faces),
            )[0][0]

        np.testing.assert_allclose(colour(2.0, 3), [0, 1, 0], atol=1e-5)
        # 5% nearer and sure of it: this pixel shows something else.
        np.testing.assert_allclose(colour(1.9, 3), [0, 0, 1], atol=1e-5)
        # The same depth without confidence says nothing; the mesh decides.
        np.testing.assert_allclose(colour(1.9, 1), [0, 1, 0], atol=1e-5)

    def test_pixels_the_photo_measured_as_floor_do_not_colour_the_item(self):
        Image.new("RGB", (128, 128), (0, 255, 0)).save(self.path)
        vertices = np.array(
            [[-1, -1, 2], [1, -1, 2], [1, 1, 2], [-1, 1, 2]], dtype=np.float32
        )
        faces = np.array([[0, 2, 1], [0, 3, 2]])
        # The floor lies at y = 0.5 (y points down the picture): the photo's
        # depth puts rows 10 and below on it. A wall stands on it at z = 2.
        floor = (np.array([0.0, -1.0, 0.0, 0.5]), 0.1)
        well_above, just_above = [0, -0.625, 2], [0, 0.125, 2]  # rows 5 and 8

        def colours(**options):
            return project_photos(
                [well_above, just_above],
                [[0, 0, -1]] * 2,
                [[0, 0, 1]] * 2,
                [self.view],
                mesh=(vertices, faces),
                **options,
            )[0]

        np.testing.assert_allclose(colours(), [[0, 1, 0]] * 2, atol=1e-5)
        # Two rows from measured floor is within how far a photo lands off. The
        # lower sample is a quarter of the way up to the higher one.
        self.addCleanup(
            setattr,
            photo_texture,
            "FLOOR_REACH_HEIGHT",
            photo_texture.FLOOR_REACH_HEIGHT,
        )
        photo_texture.FLOOR_REACH_HEIGHT = 0.5
        np.testing.assert_allclose(
            colours(floor=floor), [[0, 1, 0], [0, 0, 1]], atol=1e-5
        )
        # Above the foot of the item that margin does not apply.
        photo_texture.FLOOR_REACH_HEIGHT = 0.3
        np.testing.assert_allclose(colours(floor=floor), [[0, 1, 0]] * 2, atol=1e-5)

    def test_a_photo_colours_nothing_outside_its_outline(self):
        mask = np.zeros((16, 16), dtype=np.float32)
        mask[4:12, 4:12] = 1
        colors, coverage = self.project(
            [[0, 0, 2], [1.4, 0, 2]], dict(self.view, mask=mask)
        )
        np.testing.assert_allclose(colors, [[1, 0, 0], [0, 0, 1]], atol=1e-5)
        self.assertEqual(coverage, 0.5)

    def test_seam_feather_distrusts_silhouettes_depth_steps_and_borders(self):
        depth = np.full((100, 100), np.inf)
        depth[20:80, 20:50] = 2.0
        depth[20:80, 50:80] = 3.0
        trust = _seam_feather(depth)
        self.assertEqual(trust[10, 10], 0)  # background
        self.assertEqual(trust[50, 19], 0)  # just outside the silhouette
        self.assertEqual(trust[50, 49], 0)  # step between two surfaces
        self.assertEqual(trust[50, 35], 1)  # well inside one surface
        self.assertTrue((np.diff(trust[50, 19:22]) > 0).all())  # a ramp, not a cut
        whole = _seam_feather(np.full((100, 100), 2.0))
        self.assertEqual(whole[0, 50], 0)  # the picture's own edge
        self.assertEqual(whole[50, 50], 1)

    def test_photographed_faces_follow_facing_and_occlusion(self):
        # Back plane at z=2, an occluder in front of its right half, and one
        # triangle turned away from the camera.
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
            ]
        )
        faces = np.array([[0, 2, 1], [0, 3, 2], [4, 6, 5], [4, 7, 6], [4, 5, 6]])
        np.testing.assert_array_equal(
            photographed_faces(vertices, faces, [self.view]),
            [False, True, True, True, False],
        )
        self.assertFalse(photographed_faces(vertices, faces, []).any())

    def test_glb_writer_round_trips_geometry_uv_and_texture(self):
        import json
        import struct
        from unittest import mock

        import trimesh

        positions = np.array([[0, 0, 0], [1, 0, 0], [1, 2, 0], [0, 2, 0]], dtype=float)
        normals = np.tile([0.0, 0.0, 1.0], (4, 1))
        uv = np.array([[0, 0], [1, 0], [1, 0.75], [0, 0.75]])
        faces = np.array([[0, 1, 2], [0, 2, 3]])
        atlas = np.zeros((64, 64, 3), dtype=np.uint8)
        atlas[:32] = [200, 40, 40]  # top half of the image
        atlas[32:] = [40, 40, 200]
        for name, mime in (("jpeg", "image/jpeg"), ("png", "image/png")):
            with self.subTest(format=name):
                with mock.patch.object(texture, "TEXTURE_FORMAT", name):
                    image, found = texture.encode_texture(atlas)
                self.assertEqual(found, mime)
                path = Path(self.directory.name) / f"{name}.glb"
                texture.write_glb(path, positions, normals, uv, faces, image, mime)

                raw = path.read_bytes()
                magic, version, total = struct.unpack_from("<4sII", raw)
                self.assertEqual((magic, version, total), (b"glTF", 2, len(raw)))
                length, kind = struct.unpack_from("<I4s", raw, 12)
                self.assertEqual(kind, b"JSON")
                document = json.loads(raw[20 : 20 + length])
                self.assertEqual(document["images"][0]["mimeType"], mime)
                self.assertEqual(document["accessors"][0]["componentType"], 5123)
                # glTF puts the texture origin at the top left.
                start = document["bufferViews"][3]["byteOffset"] + 28 + length
                stored = np.frombuffer(raw, "<f4", 8, start).reshape(4, 2)
                np.testing.assert_allclose(stored[:, 1], 1 - uv[:, 1])

                mesh = trimesh.load(path, force="mesh", process=False)
                np.testing.assert_allclose(mesh.vertices, positions)
                np.testing.assert_array_equal(mesh.faces, faces)
                np.testing.assert_allclose(mesh.visual.uv, uv, atol=1e-6)
                loaded = np.asarray(
                    mesh.visual.material.baseColorTexture.convert("RGB")
                )
                self.assertEqual(loaded.shape, atlas.shape)
                tolerance = 0 if name == "png" else 6
                np.testing.assert_allclose(
                    loaded[[8, 56], 32].astype(int),
                    atlas[[8, 56], 32].astype(int),
                    atol=tolerance,
                )

    def test_large_meshes_use_wide_indices(self):
        import json
        import struct

        count = 0x10000 + 2
        positions = np.zeros((count, 3))
        positions[:, 0] = np.arange(count)
        faces = np.array([[0, 1, count - 1]])
        path = Path(self.directory.name) / "large.glb"
        texture.write_glb(
            path,
            positions,
            positions,
            np.zeros((count, 2)),
            faces,
            b"image",
            "image/png",
        )
        raw = path.read_bytes()
        (length,) = struct.unpack_from("<I", raw, 12)
        document = json.loads(raw[20 : 20 + length])
        self.assertEqual(document["accessors"][0]["componentType"], 5125)
        stored = np.frombuffer(raw, "<u4", 3, 28 + length)
        np.testing.assert_array_equal(stored, faces[0])


class ContradictedTests(unittest.TestCase):
    """Photos vote on what colour each spot of the item is."""

    def setUp(self):
        import torch

        rng = np.random.default_rng(0)
        self.item = torch.as_tensor(
            rng.uniform(0.2, 0.8, (2000, 3)), dtype=torch.float32
        )
        self.colours = self.item.repeat(5, 1, 1)
        self.weights = torch.ones(5, 2000)

    def test_photos_that_agree_are_all_used_whatever_their_exposure(self):
        self.colours[1] *= 0.7
        self.colours[2] *= 1.2
        rejected = photo_texture.contradicted(self.colours, self.weights)
        self.assertEqual(int(rejected.sum()), 0)

    def test_a_patch_of_something_else_is_rejected(self):
        self.colours[3, :100] = 1 - self.colours[3, :100].round()
        rejected = photo_texture.contradicted(self.colours, self.weights)
        self.assertGreater(float(rejected[3, :100].float().mean()), 0.9)
        rejected[3, :100] = False
        self.assertEqual(int(rejected.sum()), 0)

    def test_a_photo_of_something_else_is_not_used_at_all(self):
        import torch

        self.colours[4] = torch.tensor([0.0, 0.1, 0.9])
        with self.assertLogs("pipeline", level="INFO") as logs:
            rejected = photo_texture.contradicted(self.colours, self.weights)
        self.assertIn("Photo 5 is not used for colour", logs.output[0])
        self.assertTrue(bool(rejected[4].all()))
        self.assertEqual(int(rejected[:4].sum()), 0)

    def test_two_photos_cannot_outvote_each_other(self):
        self.colours[1] = 1 - self.colours[1]
        self.weights[2:] = 0
        rejected = photo_texture.contradicted(self.colours, self.weights)
        self.assertEqual(int(rejected.sum()), 0)


class UploadFormatTests(unittest.TestCase):
    """Runs in the Runpod image's build too, so against its pinned Pillow."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        try:
            from pillow_heif import register_heif_opener
        except ImportError:
            self.skipTest("pillow-heif is not installed")
        register_heif_opener()

    def encoded(self, kind, **options):
        picture = Image.effect_noise((64, 48), 60).convert("RGB")
        # A quarter turn, except in HEIC: pillow-heif drops it when saving.
        exif = Image.Exif()
        exif[0x0112] = 6
        data = io.BytesIO()
        picture.save(data, kind, exif=exif, **options)
        return data.getvalue()

    def prepare(self, name, data):
        path = self.folder / name
        path.write_bytes(data)
        return path, pipeline.prepare_images([path], self.folder / "work")

    def assert_refused(self, name, data):
        with self.assertLogs("pipeline", level="WARNING"):
            with self.assertRaisesRegex(ValueError, "^Photo 1 could not be read"):
                self.prepare(name, data)

    def test_accepted_formats_open_upright(self):
        second = Image.new("RGB", (64, 48))
        for name, data, (width, height) in (
            ("photo.jpg", self.encoded("JPEG"), (48, 64)),
            ("photo.png", self.encoded("PNG"), (48, 64)),
            ("photo.heic", self.encoded("HEIF"), (64, 48)),
            # Several phones store a second picture in the same .jpg.
            (
                "phone.jpg",
                self.encoded("MPO", save_all=True, append_images=[second]),
                (48, 64),
            ),
        ):
            with self.subTest(name):
                path, (prepared,) = self.prepare(name, data)
                with Image.open(prepared) as image:
                    self.assertEqual(image.format, "JPEG")
                    self.assertEqual(image.size, (width, height))
                # The original is opened again for the texture.
                self.assertEqual(photo_texture._upright_size(path), (width, height))
                self.assertEqual(
                    photo_texture._upright_photo(path).shape, (height, width, 3)
                )

    def test_large_photos_are_read_at_a_fraction_of_their_size(self):
        second = Image.new("RGB", (64, 48))
        for name, data in (
            ("photo.jpg", self.encoded("JPEG", quality=95)),
            ("phone.jpg", self.encoded("MPO", save_all=True, append_images=[second])),
            ("photo.png", self.encoded("PNG")),
            ("photo.heic", self.encoded("HEIF")),
        ):
            with self.subTest(name):
                path = self.folder / name
                path.write_bytes(data)
                whole = Image.fromarray(photo_texture._upright_photo(path))
                with patch.object(photo_texture, "LARGE_PHOTO", 800):
                    with photo_texture.open_upload(path) as source:
                        # A JPEG is never decoded at its full size.
                        self.assertEqual(
                            source.size, (32, 24) if name.endswith("jpg") else (64, 48)
                        )
                    _, (prepared,) = self.prepare(name, data)
                    photo = photo_texture._upright_photo(path)
                    # Colours are looked up in the photo by this size.
                    self.assertEqual(
                        photo_texture._upright_size(path), photo.shape[1::-1]
                    )
                half = np.asarray(whole.reduce(2), dtype=float)
                self.assertEqual(photo.shape, half.shape)
                self.assertLess(np.abs(photo - half).mean(), 4)
                with Image.open(prepared) as image:
                    self.assertEqual(
                        image.width > image.height, photo.shape[1] > photo.shape[0]
                    )

    def test_photos_with_too_many_pixels_are_refused(self):
        def assert_too_large(name, data):
            with self.assertLogs("pipeline", level="WARNING"):
                with self.assertRaisesRegex(
                    diagnostics.ScanError, "^Photo 1 has too many pixels"
                ):
                    self.prepare(name, data)

        with patch.object(photo_texture, "MAX_PIXELS", 3000):
            for name, data in (
                ("photo.png", self.encoded("PNG")),
                ("photo.heic", self.encoded("HEIF")),
                # Decoded small, this kind still takes the memory of a big one.
                ("photo.jpg", self.encoded("JPEG", progressive=True)),
            ):
                with self.subTest(name):
                    assert_too_large(name, data)
            self.prepare("photo.jpg", self.encoded("JPEG"))
            with patch.object(photo_texture, "MAX_JPEG_PIXELS", 3000):
                assert_too_large("photo.jpg", self.encoded("JPEG"))

    def test_the_largest_phone_photos_are_accepted(self):
        # The header of a small JPEG, saying that it is a big one: opening it
        # decodes nothing yet.
        data = self.encoded("JPEG")
        at = data.index(b"\xff\xc0") + 5
        self.assertEqual(data[at : at + 4], struct.pack(">HH", 48, 64))
        for size, opened in (
            ((5712, 4284), (5712, 4284)),
            ((8064, 6048), (4032, 3024)),
            ((12000, 9000), (6000, 4500)),
            ((16320, 12240), (4080, 3060)),
        ):
            with self.subTest(size):
                path = self.folder / "big.jpg"
                path.write_bytes(
                    data[:at] + struct.pack(">HH", *size[::-1]) + data[at + 4 :]
                )
                with photo_texture.open_upload(path) as source:
                    self.assertEqual(source.size, opened)

    def test_other_formats_named_jpg_are_refused(self):
        for kind in ("JPEG2000", "TIFF"):
            with self.subTest(kind):
                data = self.encoded(kind)
                # Pillow itself can read the file; the name is not what stops it.
                with Image.open(io.BytesIO(data)) as image:
                    self.assertEqual(image.format, kind)
                self.assert_refused("01.jpg", data)

    def test_damaged_photos_are_refused(self):
        for name, kind in (("01.jpg", "JPEG"), ("01.png", "PNG"), ("01.heic", "HEIF")):
            data = self.encoded(kind)
            for share in (0.2, 0.5):
                with self.subTest(kind, share=share):
                    self.assert_refused(name, data[: int(len(data) * share)])


if __name__ == "__main__":
    unittest.main()
