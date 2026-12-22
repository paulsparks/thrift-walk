"""CPU-only checks that a model faces the way its first photo saw it."""

import io
import json
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
from PIL import Image

import orient
import pipeline
from texture import write_glb


def _camera(heading, pitch, distance=2.0):
    """The (eye, down, forward) of a camera `heading` degrees round from +z
    towards +x, looking `pitch` degrees down at the origin."""
    h, p = np.radians([heading, pitch])
    forward = np.array([-np.sin(h) * np.cos(p), -np.sin(p), -np.cos(h) * np.cos(p)])
    right = np.array([np.cos(h), 0.0, -np.sin(h)])
    down = np.cross(forward, right)
    return -distance * forward, down, forward


def _heading(point):
    return np.degrees(np.arctan2(point[0], point[2]))


def _box(width, depth, height, turn_degrees, count=4000):
    rng = np.random.default_rng(1)
    points = rng.uniform(
        [-width / 2, 0, -depth / 2], [width / 2, height, depth / 2], (count, 3)
    )
    return points @ pipeline._turn_matrix(np.radians(turn_degrees)).T


def _cylinder(radius, height, count=4000):
    rng = np.random.default_rng(2)
    angle = rng.uniform(0, 2 * np.pi, count)
    r = radius * np.sqrt(rng.uniform(0, 1, count))
    return np.column_stack(
        [r * np.sin(angle), rng.uniform(0, height, count), r * np.cos(angle)]
    )


def _turned(point, turn):
    return pipeline._turn_matrix(turn) @ point


class FrontTurnTests(unittest.TestCase):
    def test_a_round_item_turns_the_first_photo_to_the_front(self):
        bottle = _cylinder(0.1, 0.5)
        for heading in (-170, -90, -20, 0, 35, 90, 135):
            with self.subTest(heading=heading):
                eye, down, forward = _camera(heading, 30)
                turn = pipeline.front_turn(bottle, eye, down, forward)
                self.assertAlmostEqual(_heading(_turned(eye, turn)), 0.0, delta=0.5)

    def test_a_box_is_squared_to_the_side_nearest_the_first_photo(self):
        box = _box(0.6, 0.3, 0.25, 20)  # long side turned 20 degrees
        # Photographed a little off the long side's middle (it faces 20 degrees).
        eye, down, forward = _camera(45, 35)
        turn = pipeline.front_turn(box, eye, down, forward)
        self.assertAlmostEqual(np.degrees(turn), -20.0, delta=1.0)
        turned = box @ pipeline._turn_matrix(turn).T
        extent = np.ptp(turned, axis=0)
        self.assertAlmostEqual(extent[0], 0.6, delta=0.02)  # long side faces +z
        self.assertAlmostEqual(extent[2], 0.3, delta=0.02)
        # From the box's end instead, the end is the front.
        eye, down, forward = _camera(20 + 80, 35)
        turn = pipeline.front_turn(box, eye, down, forward)
        self.assertAlmostEqual(np.degrees(turn), -110.0, delta=1.0)

    def test_a_round_item_is_not_squared(self):
        self.assertIsNone(pipeline._box_sides(_cylinder(0.1, 0.5)[:, [0, 2]]))
        self.assertIsNotNone(pipeline._box_sides(_box(0.4, 0.4, 0.2, 33)[:, [0, 2]]))

    def test_a_photo_from_straight_above_uses_where_the_photographer_stood(self):
        bottle = _cylinder(0.1, 0.5)
        for heading in (-120, 0, 70, 180):
            with self.subTest(heading=heading):
                eye, down, forward = _camera(heading, 89)
                turn = pipeline.front_turn(bottle, eye, down, forward)
                photographer = _turned(
                    np.array(
                        [np.sin(np.radians(heading)), 0, np.cos(np.radians(heading))]
                    ),
                    turn,
                )
                self.assertAlmostEqual(_heading(photographer), 0.0, delta=0.5)

    def test_square_turn_takes_the_smallest_turn(self):
        self.assertAlmostEqual(
            np.degrees(pipeline.square_turn(_box(0.5, 0.3, 0.2, 20))), -20, delta=1
        )
        self.assertAlmostEqual(
            np.degrees(pipeline.square_turn(_box(0.5, 0.3, 0.2, 70))), 20, delta=1
        )
        self.assertEqual(pipeline.square_turn(_cylinder(0.1, 0.5)), 0.0)


class FinishMeshTests(unittest.TestCase):
    def test_the_finished_model_records_the_turn_to_its_front(self):
        import open3d as o3d

        # A box in a tilted reconstruction space, photographed all round with
        # no table found: up comes from the photos, the front from the first.
        tilt = np.linalg.qr(np.random.default_rng(4).normal(size=(3, 3)))[0]
        if np.linalg.det(tilt) < 0:
            tilt[:, 0] *= -1
        box = o3d.geometry.TriangleMesh.create_box(0.6, 0.25, 0.3)
        box = box.subdivide_midpoint(number_of_iterations=4)  # smoothing needs some
        box.translate([-0.3, 0.0, -0.15])
        box.rotate(pipeline._turn_matrix(np.radians(25)), center=[0, 0, 0])
        box.rotate(tilt, center=[0, 0, 0])
        count = len(box.vertices)
        box.vertex_colors = o3d.utility.Vector3dVector(np.full((count, 3), 0.5))
        views = []
        for heading in range(50, 410, 60):  # first photo from 50 degrees
            eye, down, forward = _camera(heading, 30)
            pose = np.eye(4)
            pose[:3, :3] = tilt @ np.column_stack(
                [np.cross(down, forward), down, forward]
            )
            pose[:3, 3] = tilt @ eye
            views.append({"world_to_camera": np.linalg.inv(pose)})
        dense = {
            "vertices": np.asarray(box.vertices).copy(),
            "triangles": np.asarray(box.triangles).copy(),
            "colours": np.asarray(box.vertex_colors).copy(),
        }
        vertices, _, _ = pipeline._finish_mesh(box, None, dense, lambda _p: None, views)
        self.assertEqual(len(dense["vertices"]), count)
        turned = vertices @ pipeline._turn_matrix(dense["turn"]).T
        extent = np.ptp(turned, axis=0)
        # Upright, and the long side (the one the first photo saw) faces +z.
        self.assertAlmostEqual(extent[1], 0.25, delta=0.03)
        self.assertGreater(extent[0], 1.5 * extent[2])
        # The first photo, moved as the model was, is in front of it: the
        # long side faces 25 degrees and the photo was taken from 50.
        source = dense["projection_vertices"]
        a, b = source - source.mean(axis=0), vertices - vertices.mean(axis=0)
        u, _, wt = np.linalg.svd(b.T @ a)
        rotation = u @ wt
        eye = rotation @ (
            tilt @ _camera(50, 30)[0] - source.mean(axis=0)
        ) + vertices.mean(axis=0)
        self.assertAlmostEqual(_heading(_turned(eye, dense["turn"])), 25, delta=3)


POSITIONS = np.array(
    [[-0.5, 0, -0.2], [0.5, 0, -0.2], [0.5, 0.3, 0.2], [-0.5, 0.3, 0.2]]
)


def _write_model(path):
    """A four-vertex textured GLB as the worker writes them."""
    image = io.BytesIO()
    Image.new("RGB", (4, 4), (200, 30, 30)).save(image, "JPEG")
    write_glb(
        path,
        POSITIONS,
        np.tile([0.0, 0.0, 1.0], (4, 1)),
        np.array([[0, 0], [1, 0], [1, 1], [0, 1]], dtype=float),
        np.array([[0, 1, 2], [0, 2, 3]]),
        image.getvalue(),
        "image/jpeg",
    )


class TurnGlbTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / "model.glb"
        self.positions = POSITIONS
        _write_model(self.path)

    def read(self):
        raw = self.path.read_bytes()
        size = struct.unpack_from("<I", raw, 12)[0]
        document = json.loads(raw[20 : 20 + size])
        return document, raw[28 + size :]

    def test_only_positions_and_normals_turn(self):
        before, binary_before = self.read()
        pipeline.turn_glb(self.path, np.radians(90))
        after, binary = self.read()
        # Indices (12 bytes), positions, normals, UVs, then the image.
        positions = np.frombuffer(binary, "<f4", 12, 12).reshape(4, 3)
        normals = np.frombuffer(binary, "<f4", 12, 60).reshape(4, 3)
        # +z went to +x, then the model was centred again.
        expected = self.positions @ pipeline._turn_matrix(np.radians(90)).T
        expected -= [(expected[:, 0].min() + expected[:, 0].max()) / 2, 0, 0]
        np.testing.assert_allclose(positions, expected, atol=1e-6)
        np.testing.assert_allclose(normals, np.tile([1.0, 0.0, 0.0], (4, 1)), atol=1e-6)
        self.assertEqual(after["accessors"][1]["min"], positions.min(axis=0).tolist())
        self.assertEqual(after["accessors"][1]["max"], positions.max(axis=0).tolist())
        # Indices, UVs and the texture are byte for byte the same.
        self.assertEqual(binary[:12], binary_before[:12])
        self.assertEqual(binary[108:], binary_before[108:])
        for key in ("min", "max"):
            del before["accessors"][1][key], after["accessors"][1][key]
        self.assertEqual(before, after)

    def test_turning_back_restores_the_model(self):
        _, original = self.read()
        pipeline.turn_glb(self.path, 1.0)
        pipeline.turn_glb(self.path, -1.0)
        _, binary = self.read()
        np.testing.assert_allclose(
            np.frombuffer(binary, "<f4", 24, 12),
            np.frombuffer(original, "<f4", 24, 12),
            atol=1e-6,
        )
        self.assertEqual(binary[108:], original[108:])
        self.assertEqual(pipeline.glb_positions(self.path).shape, (4, 3))


class OrientScriptTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.folder = Path(self.directory.name) / "scan"
        self.folder.mkdir()
        self.model = self.folder / "model.glb"
        _write_model(self.model)
        self.original = self.model.read_bytes()

    def run_orient(self, *arguments):
        argv = ["orient.py", *arguments, str(self.folder)]
        with patch.object(sys, "argv", argv):
            orient.main()

    def test_a_backup_cut_short_is_made_again(self):
        def cut_short(source, destination):
            Path(destination).write_bytes(Path(source).read_bytes()[:100])
            raise KeyboardInterrupt

        with (
            patch.object(orient.shutil, "copy2", cut_short),
            self.assertRaises(KeyboardInterrupt),
        ):
            self.run_orient("--turn", "90", "--no-preview")
        self.assertEqual(self.model.read_bytes(), self.original)
        with self.assertLogs("orient", level="INFO"):
            self.run_orient("--turn", "90", "--no-preview")
        kept = self.folder / "model.before-turn.glb"
        self.assertEqual(kept.read_bytes(), self.original)
        self.assertNotEqual(self.model.read_bytes(), self.original)
        self.assertEqual(
            sorted(p.name for p in self.folder.iterdir()),
            ["model.before-turn.glb", "model.glb"],
        )


if __name__ == "__main__":
    unittest.main()
