"""CPU-only checks that meshing closes its surface and keeps hollows hollow."""

import unittest

import numpy as np

import pipeline


def _unit(rng, count):
    directions = rng.normal(size=(count, 3))
    return directions / np.linalg.norm(directions, axis=1, keepdims=True)


def _openings(triangles, count):
    return len(pipeline._rim_loops(np.asarray(triangles), count))


class RimTests(unittest.TestCase):
    def test_openings_that_touch_at_one_vertex_are_separate_loops(self):
        # Two triangles sharing vertex 0: each one's outline is its own loop.
        loops = pipeline._rim_loops(np.array([[0, 1, 2], [0, 3, 4]]), 5)
        self.assertEqual(sorted(sorted(loop) for loop in loops), [[0, 1, 2], [0, 3, 4]])

    def test_closed_surface_has_no_rim(self):
        tetrahedron = np.array([[0, 2, 1], [0, 1, 3], [1, 2, 3], [2, 0, 3]])
        self.assertEqual(pipeline._rim_loops(tetrahedron, 4), [])

    def test_capping_a_hole_keeps_triangles_facing_outwards(self):
        # A tetrahedron missing one face; the cap must restore a closed,
        # consistently wound surface (every edge used once in each direction).
        vertices = np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1]], dtype=float)
        open_shell = np.array([[0, 1, 3], [1, 2, 3], [2, 0, 3]])
        closed_vertices, closed, _ = pipeline._close_holes(
            vertices, open_shell, np.ones_like(vertices)
        )
        self.assertEqual(_openings(closed, len(closed_vertices)), 0)
        edges = np.concatenate(
            [closed[:, [0, 1]], closed[:, [1, 2]], closed[:, [2, 0]]]
        )
        directed = {tuple(edge) for edge in edges.tolist()}
        self.assertEqual(len(directed), len(edges))
        self.assertTrue(all((b, a) in directed for a, b in directed))


class FusionTests(unittest.TestCase):
    def test_points_remember_their_camera_and_bad_ones_are_dropped(self):
        points = np.arange(3600, dtype=float).reshape(2, 600, 3)
        points[0, 0] = np.nan
        confidence = np.full((2, 600), 2.0)
        confidence[1, :100] = 1.0  # below MIN_CONFIDENCE
        poses = np.tile(np.eye(4), (2, 1, 1))
        poses[0, :3, 3] = [1, 2, 3]
        poses[1, :3, 3] = [4, 5, 6]
        fused, colours, cameras = pipeline.fuse_views(
            points, confidence, np.full((2, 600, 3), 128.0), poses
        )
        self.assertEqual(len(fused), 599 + 500)
        self.assertEqual(cameras.shape, fused.shape)
        np.testing.assert_array_equal(cameras[0], [1, 2, 3])
        np.testing.assert_array_equal(cameras[-1], [4, 5, 6])
        self.assertTrue(np.isfinite(fused).all())
        self.assertLessEqual(colours.max(), 1.0)  # 0..255 input is rescaled


class FootprintTests(unittest.TestCase):
    def outline(self, sides):
        """Points along some sides of a 1 x 0.6 rectangle, one per centimetre."""
        t = np.arange(0, 1.0001, 0.01)
        edges = {
            "bottom": np.column_stack([t, np.zeros_like(t)]),
            "top": np.column_stack([t, np.full_like(t, 0.6)]),
            "left": np.column_stack([np.zeros(61), np.arange(0, 0.6001, 0.01)]),
            "right": np.column_stack([np.ones(61), np.arange(0, 0.6001, 0.01)]),
        }
        return np.concatenate([edges[side] for side in sides])

    def test_closed_outline_is_filled_and_stray_points_add_no_brim(self):
        outline = self.outline(["bottom", "top", "left", "right"])
        spur = np.column_stack([np.linspace(1.0, 1.3, 30), np.full(30, 0.3)])
        cells = pipeline._footprint(np.concatenate([outline, spur]), 0.01)
        self.assertAlmostEqual(len(cells) * 0.01**2, 0.6, delta=0.05)
        self.assertLess(cells[:, 0].max(), 1.06)  # the spur is not part of it

    def test_outline_with_an_unseen_side_falls_back_to_its_hull(self):
        cells = pipeline._footprint(self.outline(["bottom", "top", "left"]), 0.01)
        self.assertAlmostEqual(len(cells) * 0.01**2, 0.6, delta=0.05)


class SupportTests(unittest.TestCase):
    def setUp(self):
        import open3d as o3d

        rng = np.random.default_rng(1)
        table = np.column_stack(
            [rng.uniform(-2, 2, (6000, 2)), rng.normal(scale=0.002, size=6000)]
        )
        item = _unit(rng, 3000) * 0.3 + [0, 0, 0.3]
        self.points = np.concatenate([table, item])
        self.cloud = o3d.geometry.PointCloud()
        self.cloud.points = o3d.utility.Vector3dVector(self.points)

    def test_plane_points_at_the_item_and_a_flat_table_loses_little(self):
        voxel = pipeline._extent(self.points) / 300
        plane, cut = pipeline._find_support(self.cloud, voxel)
        self.assertGreater(plane[2], 0.99)  # normal is +z, towards the item
        self.assertAlmostEqual(plane[3], 0.0, delta=0.005)
        self.assertGreaterEqual(cut, voxel)
        self.assertLess(cut, voxel * 3)  # not the full carpet allowance

    def test_the_cameras_say_which_side_a_thin_item_is_on(self):
        import open3d as o3d

        # A floor that sags at one end and a mast standing on it: far more
        # points lie under the floor's plane than above it.
        rng = np.random.default_rng(3)
        table = np.column_stack(
            [rng.uniform(-2, 2, (6000, 2)), rng.normal(scale=0.002, size=6000)]
        )
        sag = np.column_stack(
            [rng.uniform(-2, 2, (1500, 2)), rng.uniform(-0.3, -0.05, 1500)]
        )
        mast = np.column_stack(
            [rng.normal(scale=0.01, size=(300, 2)), rng.uniform(0.05, 0.8, 300)]
        )
        points = np.concatenate([table, sag, mast])
        cloud = o3d.geometry.PointCloud()
        cloud.points = o3d.utility.Vector3dVector(points)
        towards = np.array([0.0, 0.0, 3.0]) - points  # every photo from above
        towards /= np.linalg.norm(towards, axis=1, keepdims=True)
        cloud.normals = o3d.utility.Vector3dVector(towards)
        plane, _ = pipeline._find_support(cloud, pipeline._extent(points) / 300)
        self.assertGreater(plane[2], 0.99)

    def test_a_surface_the_photos_were_taken_around_is_no_support(self):
        voxel = pipeline._extent(self.points) / 300
        above = np.array([[0, 0, 2.0], [1, 0, 2.0], [0, 1, 1.5]])
        self.assertIsNotNone(pipeline._find_support(self.cloud, voxel, 0.15, above))
        # A flat side of the item itself: photographed from both of its sides.
        around = np.array([[0, 0, 2.0], [1, 0, 2.0], [0, 1, -1.5]])
        self.assertIsNone(pipeline._find_support(self.cloud, voxel, 0.15, around))

    def test_a_surface_with_much_below_it_is_no_support(self):
        import open3d as o3d

        rng = np.random.default_rng(4)
        under = _unit(rng, 3000) * 0.3 - [0, 0, 0.5]
        points = np.concatenate([self.points, under])
        cloud = o3d.geometry.PointCloud()
        cloud.points = o3d.utility.Vector3dVector(points)
        voxel = pipeline._extent(points) / 300
        above = np.array([[0, 0, 2.0], [1, 0, 2.0], [0, 1, 1.5]])
        self.assertIsNone(pipeline._find_support(cloud, voxel, 0.15, above))

    def test_no_support_when_no_flat_surface_dominates(self):
        import open3d as o3d

        rng = np.random.default_rng(2)
        cloud = o3d.geometry.PointCloud()
        cloud.points = o3d.utility.Vector3dVector(_unit(rng, 5000))
        self.assertIsNone(pipeline._find_support(cloud, 2 / 300))


class BuildMeshTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        """A bowl (outer radius 1, wall 0.2 thick) standing on a table."""
        rng = np.random.default_rng(0)
        down = _unit(rng, 120_000)
        down = down[down[:, 2] < 0][:50_000]
        inner = down[:25_000] * 0.8
        angle = rng.uniform(0, 2 * np.pi, 8000)
        radius = rng.uniform(0.8, 1.0, 8000)
        rim = np.column_stack(
            [radius * np.cos(angle), radius * np.sin(angle), np.zeros(8000)]
        )
        table = np.column_stack(
            [rng.uniform(-4, 4, (110_000, 2)), np.full(110_000, -1.0)]
        )
        above = np.array([0.0, 0.0, 5.0])
        cls.points = np.concatenate([down, inner, rim, table])
        cls.points += rng.normal(scale=0.004, size=cls.points.shape)
        # The outside is seen from around the bowl, everything else from above.
        cls.cameras = np.concatenate(
            [
                down * 5 + [0, 0, 2.0],
                np.tile(above, (len(inner) + len(rim) + len(table), 1)),
            ]
        )
        cls.colours = np.full_like(cls.points, 0.5)

    def occupied(self, vertices, triangles, points):
        import open3d as o3d

        scene = o3d.t.geometry.RaycastingScene()
        scene.add_triangles(
            o3d.core.Tensor(vertices.astype(np.float32)),
            o3d.core.Tensor(triangles.astype(np.uint32)),
        )
        query = o3d.core.Tensor(np.asarray(points, dtype=np.float32))
        return scene.compute_occupancy(query).numpy() > 0.5

    def test_surface_is_closed_and_the_hollow_stays_hollow(self):
        vertices, triangles, _ = pipeline.build_mesh(
            self.points, self.colours, viewpoints=self.cameras
        )
        self.assertEqual(_openings(triangles, len(vertices)), 0)
        self.assertLessEqual(len(triangles), pipeline.TARGET_TRIANGLES + 50)
        # The model stands on y = 0 with y up: the rim is at y = 1.
        self.assertAlmostEqual(vertices[:, 1].min(), 0.0, places=6)
        self.assertAlmostEqual(vertices[:, 1].max(), 1.0, delta=0.08)
        inside_cavity, inside_wall = self.occupied(
            vertices, triangles, [[0, 0.6, 0], [0.75, 0.5, 0]]
        )
        self.assertFalse(inside_cavity, "The bowl was filled in")
        self.assertTrue(inside_wall)

    def test_without_cameras_the_item_is_still_closed(self):
        vertices, triangles, _ = pipeline.build_mesh(self.points, self.colours)
        self.assertEqual(_openings(triangles, len(vertices)), 0)

    def test_unseen_underside_without_a_table_is_capped(self):
        rng = np.random.default_rng(3)
        dome = _unit(rng, 120_000)
        dome = dome[dome[:, 2] > 0.05][:40_000]
        points = dome + rng.normal(scale=0.003, size=dome.shape)
        vertices, triangles, _ = pipeline.build_mesh(
            points, np.full_like(points, 0.5), viewpoints=dome * 5
        )
        self.assertEqual(_openings(triangles, len(vertices)), 0)


class MatchingTests(unittest.TestCase):
    def test_fast_search_returns_upstreams_matches(self):
        try:
            pipeline._import_mast3r()
            import torch

            from mast3r import fast_nn
        except (RuntimeError, ImportError) as exc:
            self.skipTest(f"MASt3R is not available: {exc}")

        generator = torch.Generator().manual_seed(0)
        queries = torch.randn(300, 24, generator=generator)
        database = torch.randn(5000, 24, generator=generator)
        # A small block size forces upstream down its block-by-block path.
        expected, _ = fast_nn.bruteforce_reciprocal_nns(
            queries, database, device="cpu", block_size=64, dist="dot"
        )
        original = fast_nn.bruteforce_reciprocal_nns
        with pipeline._fast_matching():
            self.assertIsNot(fast_nn.bruteforce_reciprocal_nns, original)
            found, _ = fast_nn.bruteforce_reciprocal_nns(
                queries, database, device="cpu", block_size=64, dist="dot"
            )
            # Other distance measures are left to upstream.
            fast_nn.bruteforce_reciprocal_nns(
                queries[:5], database[:50], device="cpu", dist="l2"
            )
        self.assertIs(fast_nn.bruteforce_reciprocal_nns, original)
        np.testing.assert_array_equal(found, expected)


if __name__ == "__main__":
    unittest.main()
