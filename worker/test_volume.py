"""CPU-only checks of the depth-map mesher against scenes of known shape."""

import unittest

import numpy as np
import open3d as o3d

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
