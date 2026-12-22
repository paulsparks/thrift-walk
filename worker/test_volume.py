"""CPU-only checks of the depth-map mesher against scenes of known shape."""

import unittest
from unittest import mock

import numpy as np
import open3d as o3d
import torch

import pipeline
import volume
from photo_texture import _render_depth

WIDTH, HEIGHT, FOCAL = 160, 120, 150.0
FLOOR = 0.0
# A table: a slab on four legs. (low corner, high corner) of each block.
SLAB = ((-0.5, -0.3, 0.3), (0.5, 0.3, 0.4))
LEGS = [
    ((x, y, FLOOR), (x + 0.1, y + 0.1, 0.3)) for x in (-0.5, 0.4) for y in (-0.3, 0.2)
]
BOX = ((-0.4, -0.25, FLOOR), (0.4, 0.25, 0.35))


def _block(low, high):
    mesh = o3d.geometry.TriangleMesh.create_box(*(np.subtract(high, low)))
    return mesh.translate(low)


def _scene(blocks):
    """Ray scene of the blocks standing on a large floor slab."""
    scene = o3d.t.geometry.RaycastingScene()
    for low, high in [*blocks, ((-4, -4, FLOOR - 0.2), (4, 4, FLOOR))]:
        block = _block(low, high)
        scene.add_triangles(
            o3d.core.Tensor(np.asarray(block.vertices, dtype=np.float32)),
            o3d.core.Tensor(np.asarray(block.triangles, dtype=np.uint32)),
        )
    return scene


def _camera(position, target=(0.0, 0.0, 0.2)):
    """World-to-camera matrix looking from `position` at `target` (z up)."""
    forward = np.subtract(target, position)
    forward /= np.linalg.norm(forward)
    right = np.cross(forward, [0.0, 0.0, 1.0])
    right /= np.linalg.norm(right)
    down = np.cross(forward, right)
    rotation = np.stack([right, down, forward])
    pose = np.eye(4)
    pose[:3, :3] = rotation
    pose[:3, 3] = -rotation @ np.asarray(position, dtype=float)
    return pose.astype(np.float32)


def _views(scene, positions, scale=1):
    """Perfect depth maps of the scene; `scale` multiplies the resolution."""
    width, height, focal = WIDTH * scale, HEIGHT * scale, FOCAL * scale
    K = np.array(
        [[focal, 0, width / 2 - 0.5], [0, focal, height / 2 - 0.5], [0, 0, 1]],
        dtype=np.float32,
    )
    views = []
    for position in positions:
        view = {
            "K": K,
            "world_to_camera": _camera(position),
            "depth": np.zeros((height, width), dtype=np.float32),
        }
        depth = _render_depth(scene, view)
        hit = np.isfinite(depth)
        view["depth"] = np.where(hit, depth, 0).astype(np.float32)
        view["confidence"] = np.where(hit, 3.0, 0.0).astype(np.float32)
        views.append(view)
    return views


def _ring(count, radius, height):
    angles = np.arange(count) * 2 * np.pi / count + 0.2
    return [(radius * np.cos(a), radius * np.sin(a), height) for a in angles]


AROUND = [*_ring(8, 1.9, 0.35), *_ring(6, 1.5, 1.3)]
FRAME = np.eye(3)  # the scenes are built with z up, as the grid wants


def _carve(views, low=(-0.7, -0.5, 0.0), high=(0.7, 0.5, 0.6), cell=0.02, floor=0.02):
    field, origin = volume.carve_field(
        views, FRAME, np.array(low), np.array(high), cell, "cpu", floor
    )
    return field, origin, cell


def _value(field, origin, cell, point):
    index = np.round((np.asarray(point) - origin) / cell).astype(int)
    return float(field[tuple(index)])


def _volume(vertices, triangles):
    corners = vertices[triangles]
    return float(
        np.einsum(
            "ij,ij->i", corners[:, 0], np.cross(corners[:, 1], corners[:, 2])
        ).sum()
        / 6
    )


def _edge_uses(triangles):
    edges = np.sort(
        np.concatenate(
            [triangles[:, [0, 1]], triangles[:, [1, 2]], triangles[:, [2, 0]]]
        ),
        axis=1,
    )
    return np.unique(edges, axis=0, return_counts=True)[1]


def _box_volume(low, high, floor=0.0):
    size = np.subtract(high, low).astype(float)
    size[2] = high[2] - max(low[2], floor)
    return float(np.prod(size))


class CarveTests(unittest.TestCase):
    def test_table_is_closed_and_the_space_under_it_stays_empty(self):
        field, origin, cell = _carve(_views(_scene([SLAB, *LEGS]), AROUND))
        self.assertLess(_value(field, origin, cell, (0, 0, 0.35)), 0)  # in the slab
        self.assertLess(_value(field, origin, cell, (-0.45, -0.25, 0.15)), 0)  # a leg
        self.assertGreater(_value(field, origin, cell, (0, 0, 0.15)), 0)  # under it
        self.assertGreater(_value(field, origin, cell, (0, 0, 0.5)), 0)  # above it

        vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
        self.assertTrue((_edge_uses(triangles) == 2).all())
        truth = _box_volume(*SLAB) + sum(_box_volume(*leg, 0.02) for leg in LEGS)
        # Outward-facing, and neither a filled-in block nor an eroded shell.
        self.assertGreater(_volume(vertices, triangles), 0.7 * truth)
        self.assertLess(_volume(vertices, triangles), 1.6 * truth)

    def test_underside_no_photo_saw_is_capped_at_the_floor(self):
        field, origin, cell = _carve(_views(_scene([BOX]), AROUND))
        # Deep inside, where no camera can see: solid, not hollow.
        self.assertLess(_value(field, origin, cell, (0, 0, 0.1)), 0)
        vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
        self.assertTrue((_edge_uses(triangles) == 2).all())
        self.assertGreaterEqual(vertices[:, 2].min(), 0.02 - cell)
        truth = _box_volume(*BOX, 0.02)
        self.assertAlmostEqual(_volume(vertices, triangles) / truth, 1.0, delta=0.15)

    def test_grid_can_be_turned_relative_to_the_world(self):
        # The same box, described in a world that is rotated about x.
        turn = np.array([[1, 0, 0], [0, 0, -1], [0, 1, 0]], dtype=np.float64)
        views = _views(_scene([BOX]), AROUND)
        for view in views:
            pose = view["world_to_camera"].astype(np.float64)
            pose[:3, :3] = pose[:3, :3] @ turn.T
            view["world_to_camera"] = pose.astype(np.float32)
        field, origin = volume.carve_field(
            views,
            turn.T,
            np.array([-0.7, -0.5, 0.0]),
            np.array([0.7, 0.5, 0.6]),
            0.02,
            "cpu",
            0.02,
        )
        vertices, triangles = volume.extract_surface(field, origin, 0.02, turn.T)
        truth = _box_volume(*BOX, 0.02)
        self.assertAlmostEqual(_volume(vertices, triangles) / truth, 1.0, delta=0.15)
        # World "up" is now -y... the box must stand along it, not along z.
        self.assertAlmostEqual(float(np.ptp(vertices @ turn.T[2])), 0.33, delta=0.05)

    def test_one_misplaced_photo_does_not_erase_the_item(self):
        views = _views(_scene([BOX]), AROUND)
        # A photo whose depths are half as far again sees through everything.
        views[0]["depth"] = views[0]["depth"] * 1.5
        with self.assertLogs("pipeline", level="INFO") as logs:
            field, origin, cell = _carve(views)
        self.assertIn("doubted photos: [1]", "\n".join(logs.output))
        vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
        truth = _box_volume(*BOX, 0.02)
        self.assertGreater(_volume(vertices, triangles), 0.8 * truth)

    def test_smeared_silhouettes_add_nothing(self):
        from scipy import ndimage

        scene = _scene([BOX])
        clean = _views(scene, AROUND)
        smeared = _views(scene, AROUND)
        for view in smeared:
            # Depth blurred across silhouettes, as a network's output is.
            view["depth"] = ndimage.uniform_filter(view["depth"], 5)
        volumes = []
        for views in (clean, smeared):
            field, origin, cell = _carve(views)
            volumes.append(_volume(*volume.extract_surface(field, origin, cell, FRAME)))
        self.assertAlmostEqual(volumes[1] / volumes[0], 1.0, delta=0.1)

    def test_pixels_mast3r_dropped_still_clear_the_space_around_the_item(self):
        scene = _scene([BOX])
        views = _views(scene, AROUND)
        for view, bare in zip(views, _views(_scene([]), AROUND), strict=True):
            # The table is where MASt3R drops most: photos never quite agree
            # on its height, and the less sure one loses its confidence.
            table = np.isclose(view["depth"], bare["depth"]) & (view["depth"] > 0)
            view["confidence"][table] = 0.0
        field, origin, cell = _carve(views)
        self.assertGreater(_value(field, origin, cell, (0.6, 0.4, 0.2)), 0)
        vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
        truth = _box_volume(*BOX, 0.02)
        self.assertAlmostEqual(_volume(vertices, triangles) / truth, 1.0, delta=0.15)

    def test_nothing_measured_leaves_no_surface_outside_the_box(self):
        blind = _views(_scene([BOX]), AROUND[:2])
        for view in blind:
            view["confidence"][:] = 0
        field, origin, cell = _carve(blind)
        vertices, _ = volume.extract_surface(field, origin, cell, FRAME)
        low = origin
        high = origin + (np.array(field.shape) - 1) * cell
        self.assertTrue(((vertices >= low) & (vertices <= high)).all())


def _tensor(value):
    import torch

    return torch.as_tensor(np.asarray(value, dtype=np.float32))


def _drop(views, where):
    """Zero the confidence where `where(view, on_box)` says, as MASt3R does."""
    for view, bare in zip(views, _views(_scene([]), AROUND, scale=2), strict=True):
        on_box = (view["depth"] > 0) & ~np.isclose(view["depth"], bare["depth"])
        view["raw_confidence"] = view["confidence"].copy()
        view["confidence"][where(view, on_box)] = 0.0
    return views


class RestoreDroppedTests(unittest.TestCase):
    def test_dropped_pixels_on_a_face_are_measurements_again(self):
        from scipy import ndimage

        views = _drop(_views(_scene([BOX]), AROUND, scale=2), lambda _, on_box: on_box)
        restored = volume.restore_dropped(views, 0.02, _tensor)
        for view, mask in zip(views, restored, strict=True):
            mask = mask.numpy()
            dropped = (view["confidence"] == 0) & (view["raw_confidence"] > 0)
            self.assertFalse((mask & ~dropped).any())
            # Not beside the outline, where neighbouring pixels step in depth.
            depth = view["depth"]
            step = ndimage.maximum_filter(depth, 3) > ndimage.minimum_filter(
                depth, 3
            ) * (1 + volume.EDGE_STEP)
            reach = 2 * volume.RESTORE_EDGE_PIXELS + 1
            beside = ndimage.binary_dilation(step, np.ones((reach, reach), bool))
            self.assertFalse((mask & beside).any())
        self.assertGreater(sum(int(mask.sum()) for mask in restored), 20_000)

    def test_a_stray_point_stays_dropped(self):
        def patch(view, on_box):
            rows, columns = np.nonzero(on_box)
            row, column = int(np.median(rows)), int(np.median(columns))
            view["patch"] = (slice(row - 2, row + 3), slice(column - 2, column + 3))
            chosen = np.zeros_like(on_box)
            chosen[view["patch"]] = True
            return chosen

        sound = _drop(_views(_scene([BOX]), AROUND, scale=2), patch)
        stray = _drop(_views(_scene([BOX]), AROUND, scale=2), patch)
        for view in stray:
            view["depth"][view["patch"]] *= 0.7  # hanging in front of the box
        kept = volume.restore_dropped(sound, 0.02, _tensor)
        gone = volume.restore_dropped(stray, 0.02, _tensor)
        for view, mask in zip(sound, kept, strict=True):
            self.assertTrue(mask.numpy()[view["patch"]].all())
        for view, mask in zip(stray, gone, strict=True):
            self.assertFalse(mask.numpy()[view["patch"]].any())

    def test_pixels_close_to_the_floor_stay_dropped(self):
        views = _drop(_views(_scene([BOX]), AROUND, scale=2), lambda _, on_box: on_box)
        anywhere = volume.restore_dropped(views, 0.02, _tensor)
        clear = volume.restore_dropped(
            views, 0.02, _tensor, _tensor([0.0, 0.0, 1.0]), FLOOR
        )
        lowest = FLOOR + volume.RESTORE_CELLS * 0.02
        low = 0
        for view, free, mask in zip(views, anywhere, clear, strict=True):
            points = volume._unproject(
                _tensor(view["depth"]), volume._camera(view, _tensor)
            )
            height = points[:, 2].reshape(mask.shape)
            self.assertFalse((mask & ~free).any())
            self.assertTrue((height[mask] > lowest).all())
            low += int((height[free] <= lowest).sum())
        self.assertGreater(low, 1000)  # the rule had something to keep out

    def test_photos_without_the_earlier_confidences_restore_nothing(self):
        views = _views(_scene([BOX]), AROUND[:3])
        self.assertEqual(volume.restore_dropped(views, 0.02, _tensor), [None] * 3)

    def test_an_item_mast3r_dropped_all_over_keeps_its_size(self):
        # Without its faces measured the box is only what nothing saw through,
        # which is a few cells fatter all round.
        views = _drop(_views(_scene([BOX]), AROUND, scale=2), lambda _, on_box: on_box)
        truth = _box_volume(*BOX, 0.02)
        ratios = []
        for use in (views, [dict(view, raw_confidence=None) for view in views]):
            field, origin, cell = _carve(use)
            vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
            ratios.append(_volume(vertices, triangles) / truth)
        self.assertAlmostEqual(ratios[0], 1.0, delta=0.04)
        self.assertGreater(ratios[1], 1.05)


# A small solid thing inside the box, and something standing against it.
CORE = ((-0.1, -0.08, FLOOR), (0.1, 0.08, 0.25))
NEIGHBOUR = ((0.4, -0.25, FLOOR), (0.65, 0.25, 0.2))
# Photos from one side only: ten of them within 40 degrees.
ONE_SIDE = [
    (1.9 * np.cos(angle), 1.9 * np.sin(angle), height)
    for angle in np.linspace(-0.35, 0.35, 5)
    for height in (0.35, 0.9)
]


def _outlined(views, blocks):
    """Give each photo the outline of `blocks`: the pixels that would show
    them with nothing else in the scene."""
    scene = o3d.t.geometry.RaycastingScene()
    for low, high in blocks:
        block = _block(low, high)
        scene.add_triangles(
            o3d.core.Tensor(np.asarray(block.vertices, dtype=np.float32)),
            o3d.core.Tensor(np.asarray(block.triangles, dtype=np.uint32)),
        )
    for view in views:
        view["mask"] = np.isfinite(_render_depth(scene, view)).astype(np.float32)
    return views


def _carved_volume(views):
    field, origin, cell = _carve(views)
    vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
    return _volume(vertices, triangles) if len(triangles) else 0.0


class OutlineTests(unittest.TestCase):
    """Photos that come with the item's outline ("mask")."""

    def test_what_the_outlines_leave_out_is_no_part_of_the_item(self):
        views = _views(_scene([BOX, NEIGHBOUR]), AROUND)
        field, origin, cell = _carve(views)
        self.assertLess(_value(field, origin, cell, (0.52, 0, 0.1)), 0)

        field, origin, cell = _carve(_outlined(views, [BOX]))
        self.assertGreater(_value(field, origin, cell, (0.52, 0, 0.1)), 0)
        self.assertLess(_value(field, origin, cell, (0, 0, 0.1)), 0)
        vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
        truth = _box_volume(*BOX, 0.02)
        self.assertAlmostEqual(_volume(vertices, triangles) / truth, 1.0, delta=0.15)

    def test_an_item_the_photos_see_through_is_as_big_as_its_outlines(self):
        # A glass box: the photos measure the thing inside it and the floor
        # behind it, never its faces.
        truth = _box_volume(*BOX, 0.02)
        seen = _scene([CORE])
        self.assertLess(_carved_volume(_views(seen, AROUND)), 0.2 * truth)
        whole = _carved_volume(_outlined(_views(seen, AROUND), [BOX]))
        self.assertAlmostEqual(whole / truth, 1.0, delta=0.15)

    def test_an_item_the_photos_see_through_has_no_surface_inside(self):
        # What the photos measured through the glass would leave a surface
        # (a dent or a hollow) inside the box; its outlines alone shape it.
        def pieces():
            views = _outlined(_views(_scene([CORE]), AROUND), [BOX])
            field, origin, cell = _carve(views)
            vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
            mesh = o3d.geometry.TriangleMesh(
                o3d.utility.Vector3dVector(vertices),
                o3d.utility.Vector3iVector(triangles),
            )
            return len(mesh.cluster_connected_triangles()[1])

        self.assertEqual(pieces(), 1)
        with mock.patch.object(volume, "SEE_THROUGH", 2.0):
            self.assertGreater(pieces(), 1)

    def test_a_solid_item_keeps_its_measured_shape(self):
        views = _outlined(_views(_scene([BOX]), AROUND), [BOX])
        field = _carve(views)[0]
        with mock.patch.object(volume, "SEE_THROUGH", 2.0):
            np.testing.assert_array_equal(field, _carve(views)[0])

    def test_outlines_from_one_side_do_not_say_how_far_back_the_item_goes(self):
        truth = _box_volume(*BOX, 0.02)
        views = _outlined(_views(_scene([CORE]), ONE_SIDE), [BOX])
        self.assertLess(_carved_volume(views), 0.3 * truth)

    def test_a_solid_item_is_the_same_with_outlines(self):
        table = [SLAB, *LEGS]
        views = _outlined(_views(_scene(table), AROUND), table)
        field, origin, cell = _carve(views)
        self.assertGreater(_value(field, origin, cell, (0, 0, 0.15)), 0)  # under it
        self.assertLess(_value(field, origin, cell, (-0.45, -0.25, 0.15)), 0)  # a leg
        vertices, triangles = volume.extract_surface(field, origin, cell, FRAME)
        truth = _box_volume(*SLAB) + sum(_box_volume(*leg, 0.02) for leg in LEGS)
        self.assertAlmostEqual(_volume(vertices, triangles) / truth, 1.0, delta=0.2)

    def test_one_wrong_outline_does_not_erase_the_item(self):
        truth = _box_volume(*BOX, 0.02)
        views = _outlined(_views(_scene([BOX]), AROUND), [BOX])
        views[0]["mask"][:] = 0  # the item was not found in this photo
        self.assertAlmostEqual(_carved_volume(views) / truth, 1.0, delta=0.15)

    def test_photos_without_an_outline_still_count(self):
        truth = _box_volume(*BOX, 0.02)
        views = _outlined(_views(_scene([BOX]), AROUND), [BOX])
        for view in views[3:]:
            del view["mask"]
        self.assertAlmostEqual(_carved_volume(views) / truth, 1.0, delta=0.15)

    def test_pixels_that_measured_past_the_item_are_told_apart(self):
        def share(views):
            flagged = volume.seen_through(views, _tensor)
            return np.mean(
                [
                    float(flag.sum()) / view["mask"].sum()
                    for flag, view in zip(flagged, views, strict=True)
                ]
            )

        # Nothing but floor where the outlines say the box is.
        self.assertGreater(share(_outlined(_views(_scene([]), AROUND), [BOX])), 0.3)
        self.assertLess(share(_outlined(_views(_scene([BOX]), AROUND), [BOX])), 0.1)
        # Two outlines cannot outvote each other: nothing is flagged.
        few = _outlined(_views(_scene([]), AROUND[:2]), [BOX])
        self.assertEqual(volume.seen_through(few, _tensor), [None, None])


class ThinPartTests(unittest.TestCase):
    """Parts too thin for the depth maps, which the outlines still show."""

    POST = ((-0.02, -0.02, 0.35), (0.02, 0.02, 0.56))

    def test_a_thin_part_several_photos_miss_is_made_solid_again(self):
        # The photos measured the box but looked past the post on top of it.
        views = _outlined(_views(_scene([BOX]), AROUND), [BOX, self.POST])
        middle = (0, 0, 0.46)
        with mock.patch.object(volume, "THIN_VOTES", 99):
            field, origin, cell = _carve(views, cell=0.01)
        self.assertGreater(_value(field, origin, cell, middle), 0)
        with mock.patch.object(volume, "THIN_CELLS", 20):
            field, origin, cell = _carve(views, cell=0.01)
        self.assertLess(_value(field, origin, cell, middle), 0)

    def test_scraps_do_not_come_back(self):
        views = _outlined(_views(_scene([BOX]), AROUND), [BOX, self.POST])
        with mock.patch.object(volume, "THIN_CELLS", 100_000):
            field, origin, cell = _carve(views, cell=0.01)
        self.assertGreater(_value(field, origin, cell, (0, 0, 0.46)), 0)


def _watching(positions):
    """Photos (camera only) taken from `positions`, all looking at the origin."""
    K = np.array(
        [[FOCAL, 0, WIDTH / 2 - 0.5], [0, FOCAL, HEIGHT / 2 - 0.5], [0, 0, 1]],
        dtype=np.float32,
    )
    return [
        {
            "K": K,
            "world_to_camera": _camera(position),
            "depth": np.zeros((HEIGHT, WIDTH), dtype=np.float32),
        }
        for position in positions
    ]


def _points_cloud(points):
    cloud = o3d.geometry.PointCloud()
    cloud.points = o3d.utility.Vector3dVector(points)
    return cloud


class FindItemTests(unittest.TestCase):
    """The item is what the photos look at, whatever else is in the scan."""

    def test_in_frame_counts_the_photos_that_show_a_point(self):
        views = _watching(AROUND)
        points = np.array([[0.0, 0.0, 0.2], [0.0, 0.0, 30.0], [5.0, 0.0, 0.2]])
        share, central = pipeline._in_frame(points, views)
        self.assertEqual(share[0], 1.0)  # what every photo looks at
        self.assertGreater(central[0], 0.95)
        self.assertEqual(share[1], 0.0)  # far overhead: in no photo
        self.assertTrue(0.0 < share[2] < 0.5)  # behind most of the cameras
        self.assertLess(central[2], 0.3)

    def test_the_blob_the_photos_look_at_is_the_item_not_the_biggest(self):
        rng = np.random.default_rng(5)
        item = rng.uniform(-0.15, 0.15, (800, 3)) + [0, 0, 0.2]
        furniture = rng.uniform(-0.6, 0.6, (6000, 3)) + [3.5, 0, 0.6]
        cloud = _points_cloud(np.concatenate([item, furniture]))
        chosen = np.asarray(
            pipeline._item_cluster(cloud, 0.03, _watching(AROUND)).points
        )
        self.assertLess(float(np.abs(chosen[:, 0]).max()), 0.3)
        # Without the photos there is only size to go by.
        largest = np.asarray(pipeline._item_cluster(cloud, 0.03).points)
        self.assertGreater(float(largest[:, 0].min()), 2.0)

    def test_the_blob_the_photos_outline_is_the_item_wherever_it_is(self):
        rng = np.random.default_rng(7)
        # The item is off to the side in every photo and the smaller of two.
        item = rng.uniform(-0.1, 0.1, (800, 3)) + [0.5, 0, 0.2]
        clutter = rng.uniform(-0.2, 0.2, (4000, 3)) + [-0.1, 0, 0.2]
        cloud = _points_cloud(np.concatenate([item, clutter]))
        views = _watching(AROUND)
        looked_at = np.asarray(pipeline._item_cluster(cloud, 0.03, views).points)
        self.assertLess(float(looked_at[:, 0].max()), 0.2)

        block = ((0.38, -0.12, 0.08), (0.62, 0.12, 0.32))
        chosen = np.asarray(
            pipeline._item_cluster(cloud, 0.03, _outlined(views, [block])).points
        )
        self.assertGreater(float(chosen[:, 0].min()), 0.35)
        self.assertGreater(len(chosen), 600)

    def test_outlines_that_hold_no_points_are_ignored(self):
        rng = np.random.default_rng(8)
        item = rng.uniform(-0.15, 0.15, (800, 3)) + [0, 0, 0.2]
        views = _watching(AROUND)
        for view in views:
            view["mask"] = np.zeros(view["depth"].shape, dtype=np.float32)
        chosen = pipeline._item_cluster(_points_cloud(item), 0.03, views)
        self.assertGreater(len(chosen.points), 600)

    def test_item_on_a_small_table_in_a_room_is_found_by_where_the_photos_look(self):
        rng = np.random.default_rng(6)
        item = rng.uniform(-0.15, 0.15, (3000, 3)) * [1, 1, 1] + [0, 0, 0.2]
        angle, reach = (
            rng.uniform(0, 2 * np.pi, 4000),
            0.6 * np.sqrt(rng.uniform(size=4000)),
        )
        table = np.column_stack(
            [
                reach * np.cos(angle),
                reach * np.sin(angle),
                rng.normal(scale=0.001, size=4000),
            ]
        )
        angle, reach = rng.uniform(0, 2 * np.pi, 20000), rng.uniform(3.0, 6.0, 20000)
        room = np.column_stack(
            [
                reach * np.cos(angle),
                reach * np.sin(angle),
                rng.uniform(-1.0, 2.0, 20000),
            ]
        )
        points = np.concatenate([item, table, room])
        cloud = _points_cloud(points)
        with self.assertLogs("pipeline", level="INFO") as logs:
            _, found, support, _, _, _ = pipeline._locate_item(cloud, _watching(AROUND))
        self.assertIn("No surface dominates the scan", "\n".join(logs.output))
        self.assertIsNotNone(support)
        self.assertGreater(abs(support[2]), 0.99)  # the table top
        found = np.asarray(found.points)
        self.assertLess(float(np.abs(found[:, :2]).max()), 0.3)  # the item alone
        # Without the photos nothing says the table is one: it stays with the item.
        _, lost, support, _, _, _ = pipeline._locate_item(cloud)
        self.assertIsNone(support)
        self.assertGreater(float(np.abs(np.asarray(lost.points)[:, :2]).max()), 0.5)


class SupportBesideItemTests(unittest.TestCase):
    """A flat item must not be taken for the table it lies on."""

    def setUp(self):
        rng = np.random.default_rng(9)
        # A book's cover, most of the scan, over a little of the table.
        self.block = ((-0.4, -0.25, 0.0), (0.4, 0.25, 0.1))
        cover = rng.uniform([-0.39, -0.24], [0.39, 0.24], (12000, 2))
        self.cover = np.column_stack([cover, rng.normal(0.1, 0.0005, 12000)])
        table = rng.uniform([-0.52, -0.37], [0.52, 0.37], (9000, 2))
        table = table[(np.abs(table) > [0.42, 0.27]).any(axis=1)]
        self.table = np.column_stack([table, rng.normal(0, 0.0005, len(table))])

    def find(self, points, views):
        return pipeline._support_beside_item(_points_cloud(points), 0.004, views)

    def test_the_table_is_found_beside_the_item(self):
        points = np.concatenate([self.cover, self.table])
        views = _watching(AROUND)
        plane, _ = pipeline._find_support(_points_cloud(points), 0.004)
        self.assertAlmostEqual(abs(plane[3]), 0.1, delta=0.01)  # the cover
        with self.assertLogs("pipeline", level="INFO") as logs:
            plane, cut, rise = self.find(points, _outlined(views, [self.block]))
        self.assertIn("looking beside it", "\n".join(logs.output))
        self.assertAlmostEqual(rise - plane[3], 0.0, delta=0.01)  # the table
        self.assertGreater(float((self.cover @ plane[:3] + plane[3]).min()), cut)
        # Without outlines nothing says so.
        plane, _, _ = self.find(points, _watching(AROUND))
        self.assertAlmostEqual(abs(plane[3]), 0.1, delta=0.01)

    def test_no_table_rather_than_the_item(self):
        views = _outlined(_watching(AROUND), [self.block])
        self.assertIsNone(self.find(self.cover, views))

    def test_the_cut_goes_under_an_item_that_lies_flat(self):
        # A shirt on the table, barely higher than the table is rough.
        rng = np.random.default_rng(10)
        shirt = np.column_stack(
            [self.cover[:, :2], rng.normal(0.008, 0.001, len(self.cover))]
        )
        block = ((-0.4, -0.25, 0.0), (0.4, 0.25, 0.01))
        points = np.concatenate([shirt, self.table])
        plane, cut, rise = self.find(points, _outlined(_watching(AROUND), [block]))
        self.assertAlmostEqual(rise, plane[3], delta=0.002)
        self.assertGreater(plane[2], 0.99)
        self.assertGreater(float((shirt @ plane[:3] + plane[3]).min()), cut)


class FlatItemTests(unittest.TestCase):
    """What build_mesh leaves of clothing laid out on a floor."""

    def test_the_underside_follows_a_face_that_dips(self):
        x, y = np.meshgrid(np.linspace(-0.5, 0.5, 101), np.linspace(-0.4, 0.4, 81))
        dip = 0.05 * np.exp(-(x**2 + y**2) / 0.02)
        face = np.column_stack([x.ravel(), y.ravel(), (0.03 - dip).ravel()])
        cell = 0.005
        for surface in (0.02, 0.1):  # below and above the face
            under, top = pipeline._flat_profile(face, cell, surface)(*face[:, :2].T)
            gap = face[:, 2] - under
            self.assertGreater(float(gap.min()), 2 * cell)
            self.assertLess(float(under.max()), surface + 1e-9)
            self.assertGreater(float((top - face[:, 2]).min()), 0)

    def test_unseen_space_ends_at_the_items_points(self):
        # A sheet photographed from above, with no floor found under it: what
        # lies below it no photo sees.
        sheet = ((-0.4, -0.25, 0.4), (0.4, 0.25, 0.42))
        views = _views(_scene([sheet]), _ring(8, 1.2, 1.6))
        corners = np.array(
            [(x, y, z) for x in (-0.4, 0.4) for y in (-0.25, 0.25) for z in (0.4, 0.42)]
        )
        args = (views, FRAME, np.array([-0.5, -0.35, 0.0]), np.array([0.5, 0.35, 0.5]))
        inside = []
        for extent in (None, corners):
            field, origin = volume.carve_field(*args, 0.02, "cpu", extent=extent)
            self.assertLess(_value(field, origin, 0.02, (0, 0, 0.4)), 0)
            inside.append(_value(field, origin, 0.02, (0, 0, 0.2)) < 0)
        self.assertEqual(inside, [True, False])

    def test_floor_in_one_photos_outline_is_no_part_of_the_item(self):
        item = ((-0.15, -0.15, 0.0), (0.15, 0.15, 0.2))
        scrap = ((0.45, -0.1, 0.0), (0.6, 0.1, 0.1))
        views = _outlined(_views(_scene([item, scrap]), AROUND), [item, scrap])
        for view in views[1:]:  # only the first photo has the scrap in frame
            (height, width), K = view["depth"].shape, view["K"].copy()
            top, left = height * 2 // 5, width * 2 // 5
            K[0, 2] -= left
            K[1, 2] -= top
            view["K"] = K
            for key in ("depth", "confidence", "mask"):
                view[key] = view[key][top : height - top, left : width - left]
        spot = torch.tensor([[0.52, 0.0, 0.05]])

        def in_frame(view):
            tensor = torch.as_tensor
            camera = {**volume._camera(view, tensor), "depth": tensor(view["depth"])}
            return bool(volume._project(spot, camera, torch.tensor)[1])

        self.assertTrue(in_frame(views[0]))
        views = [views[0], *(view for view in views[1:] if not in_frame(view))]
        self.assertGreaterEqual(len(views), 10)
        field, origin, cell = _carve(views)
        self.assertLess(_value(field, origin, cell, (0, 0, 0.1)), 0)
        self.assertGreater(_value(field, origin, cell, (0.52, 0, 0.05)), 0)


class BuildMeshTests(unittest.TestCase):
    def setUp(self):
        self.cells = pipeline.CARVE_CELLS
        pipeline.CARVE_CELLS = 70
        self.addCleanup(setattr, pipeline, "CARVE_CELLS", self.cells)

    def _cloud(self, views):
        """Every photo's depth map as world points, plus who saw them."""
        points, cameras = [], []
        height, width = views[0]["depth"].shape
        ys, xs = np.mgrid[:height, :width]
        pixels = np.stack([xs, ys, np.ones_like(xs)], axis=-1).reshape(-1, 3)
        for view in views:
            pose = view["world_to_camera"].astype(np.float64)
            depth = view["depth"].reshape(-1)
            seen = depth > 0
            camera = (pixels @ np.linalg.inv(view["K"]).T) * depth[:, None]
            world = (camera - pose[:3, 3]) @ pose[:3, :3]
            points.append(world[seen])
            centre = -pose[:3, :3].T @ pose[:3, 3]
            cameras.append(np.broadcast_to(centre, world[seen].shape))
        return np.concatenate(points), np.concatenate(cameras)

    def test_table_keeps_its_legs_apart(self):
        views = _views(_scene([SLAB, *LEGS]), AROUND, scale=2)
        points, cameras = self._cloud(views)
        vertices, triangles, _ = pipeline.build_mesh(
            points, np.full_like(points, 0.5), photo_views=views, viewpoints=cameras
        )
        self.assertTrue((_edge_uses(triangles) == 2).all())
        self.assertLessEqual(len(triangles), pipeline.TARGET_TRIANGLES)
        # Standing on y = 0 with the slab on top (glTF is y-up).
        self.assertAlmostEqual(float(vertices[:, 1].min()), 0.0, places=6)
        truth = _box_volume(*SLAB) + sum(_box_volume(*leg) for leg in LEGS)
        self.assertLess(_volume(vertices, triangles), 1.6 * truth)
        # Nothing between the legs: no vertex near the middle below the slab.
        middle = (np.abs(vertices[:, 0]) < 0.25) & (np.abs(vertices[:, 2]) < 0.1)
        self.assertGreater(float(vertices[middle, 1].min()), 0.2)

    def test_points_just_above_the_floor_do_not_colour_the_item(self):
        views = _views(_scene([BOX]), AROUND, scale=2)
        points, cameras = self._cloud(views)
        # Carpet pile and shadow reach a little way up the sides: red there,
        # the item itself blue.
        colours = np.where(points[:, 2:] < 0.03, [1.0, 0.0, 0.0], [0.0, 0.0, 1.0])
        pipeline.CARVE_CELLS = 200  # fine enough to have vertices that low
        dense = {}
        pipeline.build_mesh(
            points, colours, dense=dense, photo_views=views, viewpoints=cameras
        )
        # The colours texturing falls back on where no photo shows the surface.
        self.assertLess(float(dense["colours"][:, 0].max()), 0.5)

    def test_a_part_lying_along_the_floor_keeps_its_own_colour(self):
        # A low bar sticks out from the box, like a trailing leg: green, the
        # box blue. Nothing stands above the bar to lend it a colour.
        bar = ((0.4, -0.1, FLOOR), (0.9, 0.1, 0.06))
        views = _views(_scene([BOX, bar]), AROUND, scale=2)
        points, cameras = self._cloud(views)
        colours = np.where(points[:, :1] > 0.42, [0.0, 1.0, 0.0], [0.0, 0.0, 1.0])
        pipeline.CARVE_CELLS = 200
        dense = {}
        pipeline.build_mesh(
            points, colours, dense=dense, photo_views=views, viewpoints=cameras
        )
        # The model stands on y = 0, centred, with the bar at one end: the end
        # that stays low. Its sides and top; the underside has its own rule.
        vertices = dense["vertices"]
        end = vertices[:, 0] > 0.35
        if vertices[end, 1].max() > 0.2:
            end = vertices[:, 0] < -0.35
        along = end & (vertices[:, 1] > 0.03)
        self.assertGreater(int(along.sum()), 20)
        self.assertGreater(float(dense["colours"][along, 1].min()), 0.5)

    def test_a_small_item_on_a_wide_floor_is_looked_at_again_up_close(self):
        small = ((-0.1, -0.07, FLOOR), (0.1, 0.07, 0.12))
        # Furniture at the edge of some photos sets the scale of the scan.
        furniture = [
            ((2.6, -1.0, FLOOR), (3.4, 1.0, 0.8)),
            ((-1.0, 2.6, FLOOR), (1.0, 3.4, 0.8)),
        ]
        views = _views(_scene([small, *furniture]), AROUND, scale=2)
        points, cameras = self._cloud(views)
        with self.assertLogs("pipeline", level="INFO") as logs:
            vertices, triangles, _ = pipeline.build_mesh(
                points, np.full_like(points, 0.5), photo_views=views, viewpoints=cameras
            )
        self.assertIn("The item is small in the scan", "\n".join(logs.output))
        self.assertTrue((_edge_uses(triangles) == 2).all())
        self.assertAlmostEqual(float(np.ptp(vertices[:, 1])), 0.12, delta=0.03)
        self.assertAlmostEqual(float(np.ptp(vertices[:, 0])), 0.2, delta=0.05)

    def test_contradicting_depths_fall_back_to_the_points(self):
        views = _views(_scene([BOX]), AROUND, scale=2)
        points, cameras = self._cloud(views)
        for view in views:
            view["depth"] = view["depth"] * 3  # every photo sees through it all
        with self.assertLogs("pipeline", level="WARNING") as logs:
            vertices, triangles, _ = pipeline.build_mesh(
                points, np.full_like(points, 0.5), photo_views=views, viewpoints=cameras
            )
        self.assertIn("using the points alone", "\n".join(logs.output))
        self.assertTrue((_edge_uses(triangles) == 2).all())
        self.assertAlmostEqual(float(np.ptp(vertices[:, 1])), 0.35, delta=0.08)


if __name__ == "__main__":
    unittest.main()
