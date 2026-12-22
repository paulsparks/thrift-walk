"""CPU-only checks that meshing closes its surface and keeps hollows hollow."""

import unittest
from unittest import mock

import numpy as np

import outline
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


def _photo(heading, pitch, roll=0.0, turn=None):
    """A photo's view record: a camera on a ring around the origin, looking
    `pitch` degrees down at it, turned `roll` degrees about its own axis, in a
    world turned by `turn` (whose up is then turn @ +y)."""
    h, p, r = np.radians([heading, pitch, roll])
    forward = np.array([-np.sin(h) * np.cos(p), -np.sin(p), -np.cos(h) * np.cos(p)])
    right = np.cross(forward, [0.0, 1.0, 0.0])
    right /= np.linalg.norm(right)
    down = np.cross(forward, right)
    # Roll: turn the camera's x and y about its z.
    right, down = (
        np.cos(r) * right + np.sin(r) * down,
        -np.sin(r) * right + np.cos(r) * down,
    )
    pose = np.eye(4)
    turn = np.eye(3) if turn is None else turn
    pose[:3, :3] = turn @ np.column_stack([right, down, forward])
    pose[:3, 3] = turn @ (-2.0 * forward)
    return {"world_to_camera": np.linalg.inv(pose)}


class CameraUpTests(unittest.TestCase):
    def test_up_is_square_to_the_photos_sideways(self):
        tilt = np.linalg.qr(np.random.default_rng(3).normal(size=(3, 3)))[0]
        if np.linalg.det(tilt) < 0:
            tilt[:, 0] *= -1
        views = [
            _photo(heading, 35 + heading % 20, 2.0, tilt)
            for heading in range(0, 360, 45)
        ]
        up = pipeline._camera_up(views)
        self.assertGreater(up @ (tilt @ [0.0, 1.0, 0.0]), np.cos(np.radians(5)))

    def test_a_narrow_arc_from_above_still_finds_up(self):
        views = [_photo(heading, 50) for heading in (0, 10, 20, 30)]
        self.assertGreater(pipeline._camera_up(views)[1], 0.999)

    def test_photos_that_disagree_give_no_up(self):
        # Turned every which way between photos, as a video frame on its side.
        rolls = (0, 90, 45, -60, 120, -30, 75, 15)
        views = [_photo(45 * index, 30, roll) for index, roll in enumerate(rolls)]
        self.assertIsNone(pipeline._camera_up(views))

    def test_without_a_table_the_item_stands_as_photographed(self):
        tilt = np.linalg.qr(np.random.default_rng(4).normal(size=(3, 3)))[0]
        if np.linalg.det(tilt) < 0:
            tilt[:, 0] *= -1
        views = [_photo(heading, 30, 0.0, tilt) for heading in range(0, 360, 60)]
        # A tall thin box, upright in the photographed world.
        rng = np.random.default_rng(5)
        box = rng.uniform([-0.1, 0.0, -0.1], [0.1, 1.0, 0.1], (2000, 3))
        stood = pipeline._stand_on_bottom(box @ tilt.T, None, None, views)
        extent = np.ptp(stood, axis=0)
        self.assertGreater(extent[1], 4 * max(extent[0], extent[2]))
        self.assertAlmostEqual(stood[:, 1].min(), 0.0)


class MisplacedPhotoTests(unittest.TestCase):
    """A photo whose outline misses the item the others outline is dropped."""

    K = np.array([[60.0, 0, 32], [0, 60.0, 32], [0, 0, 1]])

    def outlined(self, view, points):
        """The photo `view` with the outline `points` make in it."""
        pose = np.asarray(view["world_to_camera"])
        camera = points @ pose[:3, :3].T + pose[:3, 3]
        pixels = np.rint((camera @ self.K.T)[:, :2] / camera[:, 2:]).astype(int)
        mask = np.zeros((64, 64), dtype=np.float32)
        inside = ((pixels >= 0) & (pixels < 64)).all(axis=1)
        mask[pixels[inside, 1], pixels[inside, 0]] = 1
        confidence = np.full((64, 64), 3.0)
        return dict(
            view, K=self.K, depth=np.ones((64, 64)), mask=mask, confidence=confidence
        )

    def setUp(self):
        rng = np.random.default_rng(6)
        angle = rng.uniform(0, 2 * np.pi, 20000)
        self.bottle = np.column_stack(
            [0.2 * np.cos(angle), rng.uniform(-0.5, 0.5, 20000), 0.2 * np.sin(angle)]
        )
        self.views = [
            self.outlined(_photo(heading, 20), self.bottle)
            for heading in range(0, 360, 45)
        ]

    def test_photos_in_place_are_kept(self):
        self.assertEqual(pipeline._misplaced_photos(self.bottle, self.views), [])

    def test_a_photo_placed_beside_the_item_is_dropped(self):
        # Taken from straight above, but placed by the reconstruction low down
        # and off to one side: its outline is a small disc in the middle of
        # the picture, where the item would show tall towards its edge.
        above = self.outlined(_photo(0, 89), self.bottle)
        placed = _photo(100, 5)["world_to_camera"].copy()
        placed[0, 3] += 0.6
        self.views.append(dict(above, world_to_camera=placed))
        # MASt3R trusts that photo's depth nowhere.
        self.views[-1]["confidence"] = np.ones((64, 64))
        self.assertEqual(
            pipeline._misplaced_photos(self.bottle, self.views), [len(self.views) - 1]
        )

    def test_a_photo_mast3r_trusts_is_kept_although_its_outline_differs(self):
        # The item turned over between photos: the outline is somewhere else,
        # but the photo is placed well enough to carve and colour with.
        above = self.outlined(_photo(0, 89), self.bottle)
        placed = _photo(100, 5)["world_to_camera"].copy()
        placed[0, 3] += 0.6
        self.views.append(dict(above, world_to_camera=placed))
        self.assertEqual(pipeline._misplaced_photos(self.bottle, self.views), [])

    def test_never_leaves_too_few_outlined_photos(self):
        # Outlines are only used with at least outline.MIN_PHOTOS of them
        # (outline.add_outlines). Leaving photos out must not go below that.
        above = self.outlined(_photo(0, 89), self.bottle)
        placed = _photo(100, 5)["world_to_camera"].copy()
        placed[0, 3] += 0.6
        wrong = dict(above, world_to_camera=placed, confidence=np.ones((64, 64)))
        for good in ([0, 4], [0, 3, 6]):
            for count in (1, 2):
                with self.subTest(good=len(good), wrong=count):
                    views = [self.views[i] for i in good] + [wrong] * count
                    dropped = pipeline._misplaced_photos(self.bottle, views)
                    self.assertGreaterEqual(
                        len(views) - len(dropped), outline.MIN_PHOTOS
                    )

    def test_its_points_and_view_are_left_out(self):
        self.views.append(
            dict(self.views[1], world_to_camera=self.views[5]["world_to_camera"])
        )
        self.views[-1]["mask"] = np.zeros((64, 64), dtype=np.float32)
        self.views[-1]["mask"][:8, :8] = 1
        self.views[-1]["confidence"] = np.ones((64, 64))
        cameras = [np.linalg.inv(v["world_to_camera"])[:3, 3] for v in self.views]
        viewpoints = np.repeat(np.array(cameras[-2:]), [100, 50], axis=0)
        # All on the item's axis, which every photo in place outlines.
        kept, _, views, seen_from = pipeline._drop_misplaced_photos(
            np.zeros((150, 3)),
            np.zeros((150, 3)),
            self.views,
            viewpoints,
        )
        self.assertEqual(len(views), len(self.views) - 1)
        self.assertEqual(len(kept), 100)
        np.testing.assert_allclose(seen_from, viewpoints[:100])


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

    def test_a_mirrored_layer_just_below_is_still_support(self):
        import open3d as o3d

        # A bottle on a glossy table, which mirrors it into a thin layer
        # under the table, more of it than SUPPORT_BELOW allows.
        rng = np.random.default_rng(5)
        table = np.column_stack(
            [rng.uniform(-2, 2, (6000, 2)), rng.normal(scale=0.002, size=6000)]
        )
        angle = rng.uniform(0, 2 * np.pi, 3000)
        bottle = np.column_stack(
            [0.2 * np.cos(angle), 0.2 * np.sin(angle), rng.uniform(0, 2, 3000)]
        )
        mirrored = bottle[:1500] * [1, 1, -0.04] - [0, 0, 0.08]
        points = np.concatenate([table, bottle, mirrored])
        cloud = o3d.geometry.PointCloud()
        cloud.points = o3d.utility.Vector3dVector(points)
        voxel = pipeline._extent(points) / 300
        self.assertGreater(np.mean(points[:, 2] < -3 * voxel), pipeline.SUPPORT_BELOW)
        above = np.array([[0, 0, 3.0], [1, 0, 3.0], [0, 1, 2.5]])
        plane, _ = pipeline._find_support(cloud, voxel, 0.15, above)
        self.assertGreater(plane[2], 0.99)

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


class SecondLookTests(unittest.TestCase):
    """A small item is looked for twice; the second look is optional."""

    def setUp(self):
        import open3d as o3d

        points = np.random.default_rng(4).uniform(0, 1, (1000, 3))
        self.item = o3d.geometry.PointCloud(o3d.utility.Vector3dVector(points))
        self.support = np.array([0.0, 0.0, 1.0, 0.0])
        self.first = (self.item, self.item, self.support, 0.25, None, 0.01)

    def build(self, *looks):
        """Run build_mesh with these outcomes of _locate_item. Returns what it
        meshed, and the floor it reported."""
        points, dense = np.asarray(self.item.points), {}
        with (
            mock.patch.object(pipeline, "MESHER", "poisson"),
            mock.patch.object(pipeline, "_locate_item", side_effect=looks) as locate,
            mock.patch.object(pipeline, "_poisson_mesh") as mesher,
            mock.patch.object(pipeline, "_finish_mesh"),
        ):
            pipeline.build_mesh(
                points, np.full_like(points, 0.5), dense=dense, photo_views=[{}]
            )
        self.assertEqual(locate.call_count, 2)
        return mesher.call_args.args, dense["floor"]

    def test_a_failed_second_look_keeps_the_first(self):
        failure = RuntimeError("Nothing was left after removing the support surface")
        with self.assertLogs(pipeline.log, "WARNING") as logs:
            (pcd, corners, support, level, _), floor = self.build(self.first, failure)
        self.assertIn("Nothing was left", logs.output[0])
        np.testing.assert_array_equal(corners, np.asarray(self.item.points))
        self.assertEqual(len(pcd.points), len(self.item.points))
        self.assertIs(support, self.support)
        self.assertEqual(level, 0.25)
        self.assertIs(floor[0], self.support)

    def test_a_better_second_look_is_used(self):
        import open3d as o3d

        points = np.random.default_rng(5).uniform(0, 1, (1500, 3))
        closer = o3d.geometry.PointCloud(o3d.utility.Vector3dVector(points))
        (_, corners, support, level, _), _ = self.build(
            self.first, (closer, closer, self.support * 2, 0.5, None, 0.005)
        )
        self.assertEqual(len(corners), 1500)
        np.testing.assert_array_equal(support, self.support * 2)
        self.assertEqual(level, 0.5)

    def test_a_failed_first_look_fails_the_scan(self):
        points = np.asarray(self.item.points)
        failure = RuntimeError("The reconstructed point cloud has no extent")
        with (
            mock.patch.object(pipeline, "_locate_item", side_effect=failure) as locate,
            self.assertRaisesRegex(RuntimeError, "no extent"),
        ):
            pipeline.build_mesh(points, np.full_like(points, 0.5), photo_views=[{}])
        self.assertEqual(locate.call_count, 1)


class FlattenNoiseTests(unittest.TestCase):
    """Lumps go, edges stay."""

    def setUp(self):
        import open3d as o3d

        box = o3d.geometry.TriangleMesh.create_box(1, 1, 1).subdivide_midpoint(5)
        self.triangles = np.asarray(box.triangles)
        self.true = np.asarray(box.vertices)
        noise = np.random.default_rng(0).normal(scale=0.004, size=self.true.shape)
        self.noisy = self.true + noise

    def off_faces(self, vertices):
        """Mean distance to the nearest face plane of the box."""
        planes = np.concatenate([np.abs(vertices), np.abs(vertices - 1)], axis=1)
        return float(planes.min(axis=1).mean())

    def test_faces_get_flatter_and_edges_stay_sharp(self):
        flat = pipeline._flatten_noise(self.noisy, self.triangles, 20)
        self.assertLess(self.off_faces(flat), 0.5 * self.off_faces(self.noisy))
        corners = (np.abs(self.true - 0.5) > 0.49).sum(axis=1) >= 2  # the edges
        moved = np.linalg.norm(flat - self.true, axis=1)[corners]
        self.assertLess(float(moved.mean()), 0.01)

    def test_zero_passes_changes_nothing(self):
        self.assertIs(
            pipeline._flatten_noise(self.noisy, self.triangles, 0), self.noisy
        )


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
