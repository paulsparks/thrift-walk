"""Photos -> 3D model (.glb).

Stages:
  1. prepare_images          normalise uploads (HEIC, EXIF rotation) to JPEG
  2. reconstruct_point_cloud MASt3R: multi-view photos -> coloured 3D points
  3. build_mesh              Open3D: clean, surface-reconstruct, decimate
  4. export_textured_glb     bake dense colors onto the simplified game mesh

Run it by hand to test without the queue:

    python worker/pipeline.py photo1.jpg photo2.jpg ... -o model.glb
    python worker/pipeline.py --demo-sphere -o sphere.glb   # no GPU / MASt3R needed
"""

from __future__ import annotations

import argparse
import logging
import os
import shutil
import sys
import tempfile
from collections.abc import Callable, Sequence
from contextlib import contextmanager
from functools import wraps
from pathlib import Path

import numpy as np

import outline
from diagnostics import ScanError, log_resources, stage, timed

log = logging.getLogger("pipeline")

WORKER_DIR = Path(__file__).resolve().parent
MAST3R_DIR = WORKER_DIR / "mast3r"

MODEL_NAME = "naver/MASt3R_ViTLarge_BaseDecoder_512_catmlpdpt_metric"
IMAGE_SIZE = 512  # MASt3R's native resolution
MIN_CONFIDENCE = 1.5  # drop points MASt3R is unsure about
# The least angle between the photos' viewing directions, once MASt3R has
# placed them, for a scan to go on. Below it MASt3R has put every camera on one
# side of the item (as with a clear bottle on carpet, 3.9 degrees, though the
# photos went all the way round), and no model can come of it. Of the test
# sets, every other one spans 16 degrees or more, and those that work 58 or
# more.
MIN_VIEW_SPREAD_DEGREES = 10.0
# With no table to stand the item on, up is taken from the photos: a phone held
# upright keeps the photo's left-to-right level however far it tilts down, so
# up is the direction square to every photo's sideways one. It is trusted when
# those sideways directions lie this close to one plane (the smallest
# eigenvalue of their scatter over the middle one). The user's own sets came
# under 0.1 and their up within 7 degrees of the table's (an item flipped over
# mid-shoot, 18); two phone captures turned between photos came out at 0.18
# and 0.24.
CAMERA_UP_FLATNESS = 0.15
# Triangle budget for the final model (roughly half as many vertices). Lower is
# lighter for multiplayer; override per run with e.g. SCAN_TARGET_TRIANGLES=3000.
TARGET_TRIANGLES = int(os.environ.get("SCAN_TARGET_TRIANGLES", "6000"))
# Smoothing passes before decimation. Photo scans are bumpy; smoothing flattens
# that noise so the decimator can collapse flat areas into a few big triangles.
# 0 turns it off; higher is flatter (and rounds sharp edges slightly more).
SMOOTH_ITERATIONS = int(os.environ.get("SCAN_SMOOTHING", "10"))
# Passes that even out the lumps depth noise leaves on the detailed surface
# without rounding its edges (see _flatten_noise). 0 turns it off; more keeps
# flattening, at the cost of shallow detail.
FLATTEN_PASSES = int(os.environ.get("SCAN_FLATTENING", "20"))
# Faces that point this differently (length of the difference between their unit
# normals: 0.35 is 20 degrees) hardly count as the same surface.
FLATTEN_ANGLE = 0.35
FLATTEN_VERTEX_PASSES = 25
# Surface detail before decimation: each step up doubles the grid. 8 is a little
# crisper on well-photographed sides but slower, and it also keeps the noise on
# sides the photos only glanced at.
POISSON_DEPTH = int(os.environ.get("SCAN_POISSON_DEPTH", "7"))
if not 6 <= POISSON_DEPTH <= 9:
    raise ValueError("SCAN_POISSON_DEPTH must be between 6 and 9")
# Smoothing passes on the final low-poly mesh, to even out jagged vertices.
SMOOTH_FINAL_ITERATIONS = int(os.environ.get("SCAN_VERTEX_SMOOTHING", "2"))
# The item is resampled on a grid this many cells across its own diagonal,
# however much floor the photos also show. Finer keeps the noise on sides the
# photos only glanced at; coarser rounds off edges.
ITEM_VOXELS = 150
# How the surface is built. "carve" uses the photos' depth maps and what they
# saw through (see volume.py); "poisson" fits a smooth surface to the merged
# points alone, and is what a scan without camera records falls back to.
MESHER = os.environ.get("SCAN_MESHER", "carve")
if MESHER not in ("carve", "poisson"):
    raise ValueError("SCAN_MESHER must be carve or poisson")
# Cells across the item's diagonal on the carving grid.
CARVE_CELLS = int(os.environ.get("SCAN_CARVE_CELLS", "200"))
# Scanned points in this lowest share of the item's height are not trusted for
# colour: see _carve_mesh.
FLOOR_BAND = 0.3
POISSON_THREADS = int(os.environ.get("SCAN_POISSON_THREADS", "8"))
if POISSON_THREADS < 1:
    raise ValueError("SCAN_POISSON_THREADS must be positive")
# Whoever takes the photos keeps the item in frame. A part of the scan counts
# as looked at when at least this share of the photos have it in frame.
LOOKED_AT = 0.7
# Least share of the points the item's table or floor holds: of the whole
# scan, and of the looked-at part when nothing dominates the whole scan (an
# item on a small table in a room).
SUPPORT_SHARE = 0.4
SUPPORT_SHARE_LOOKED_AT = 0.15
# Most of the looked-at part that may lie below such a surface, counting only
# what lies deeper than this share of the height of what stands on it. The
# glossy black table under a clear bottle mirrored it into the layer just
# below (12% of the points, 2% past the depth); of the test sets, those this
# rejects for what lies below have 20% or more of it past the depth.
SUPPORT_BELOW = 0.1
SUPPORT_BELOW_DEPTH = 0.1
# An item found with fewer points than this, at the scene's scale, is looked
# for again with only its surroundings.
ITEM_POINTS = 2000
# With the item outlined in the photos (outline.py): a point is the item's
# when at least this share of the outlined photos that have it in frame
# outline it.
OUTLINED = 0.6
# ... and its colour is the item's own, not that of the floor beside it, when
# this share has it more than this many pixels inside the outline.
OUTLINED_WELL = 0.9
OUTLINE_INNER = 4
# A flat surface that takes more than this share of the outlined item's points
# with it is not what the item stands on but the item itself (the cover of a
# book, a cereal box's front) or a floor the item is sunk in (a game controller
# on carpet). Those took 0.99 or more; every sound table or floor 0.3 or less,
# and that of a model ship MASt3R could not make out 0.61.
SUPPORT_TAKES_ITEM = 0.8
# An item no higher than this share of its width (the diagonal of what it
# covers) lies flat: clothing on a floor is barely higher than the cut itself,
# which would take its face or open holes in it. Its outlines tell it from the
# surface, so the cut goes under it instead, this many voxels below its lowest
# points (a percentile, as a few always stray). Clothing and books came to
# 0.16 at most, everything else to 0.27 (a tissue box) or more.
FLAT_ITEM = 0.2
# The surface beside a flat item may lie this many cuts above its middle: a
# plain garment is often measured a little into the floor. One further up is
# not what the item lies on.
FLAT_ITEM_SUNK = 1.0
FLAT_ITEM_LOWEST = 0.5
FLAT_ITEM_BELOW = 6.0
# The underside of a flat item is level with the surface, or with this
# percentile of the item's heights if that is lower, and at least this many carving cells below its face where that dips lower:
# photos of a plain garment put its middle anywhere, even under the floor.
UNDERSIDE_LEVEL = 5.0
UNDERSIDE_CELLS = 4.0
# The face's height is averaged over patches this many cells wide.
UNDERSIDE_PATCH = 6
# Space no photo measured is no part of a flat item this many cells above its
# face: the outlines alone, all seen from above, would make a mound of it.
FACE_CELLS = 3.0
SUPPORT_SAMPLE = 200_000
# A photo MASt3R placed wrongly paints what it shows onto the wrong part of the
# model and carves with its outline where the item is not. Such a photo's
# outline, grown by MISPLACED_GROW pixels, covers less than MISPLACED_OUTLINE
# of what the other photos outline as the item (the top-down shot of a clear
# jug: 0.32), and MASt3R itself kept under MISPLACED_KEPT of its pixels (that
# shot: none). Of the test sets' photos, all but a handful MASt3R also all but
# dropped cover 0.49 or more, and every photo of the oil bottle, tissue box
# and cannon 0.58 or more. A photo taken after the item was turned over
# misses the outline too, but is placed well enough to keep.
MISPLACED_OUTLINE = 0.4
MISPLACED_KEPT = 0.1
MISPLACED_GROW = 2
MISPLACED_SAMPLE = 60_000
# The model's front is the side its first photo shows (see front_turn). A
# footprint (the item seen from straight above) that fills at least this share
# of the smallest rectangle around it is a box, and its front is squared to its
# nearest side. A round one fills pi/4 (0.79); the scanned tissue boxes and oil
# bottle fill 0.93 to 0.98, a jug with a handle and the cannon 0.73 to 0.82.
FRONT_BOX_FILL = 0.88
# A first photo whose position lies less than this share of its distance from
# the item off to the side was taken from nearly straight above (within about
# 15 degrees). The bottom edge of the picture, where the photographer stood,
# then says which side it shows.
FRONT_STEEP = 0.25

# Called with a 0-100 percentage as the pipeline advances.
ProgressFn = Callable[[int], None]


def _ignore_progress(_percent: int) -> None:
    pass


def reconstruction_subsample() -> int:
    value = int(os.environ.get("SCAN_SUBSAMPLE", "8"))
    if value not in (4, 8):
        raise ValueError("SCAN_SUBSAMPLE must be 4 (dense) or 8 (default)")
    return value


@contextmanager
def _alignment_progress(module, report: ProgressFn):
    """Bridge upstream's tqdm counters without modifying the MASt3R checkout.

    Workers run one reconstruction per process. Restore all hooks even when a
    scan fails. Counts represent completed work, not estimated wall-clock time.
    """
    original_tqdm = module.tqdm
    originals = {}
    last = 10

    def emit(percent):
        nonlocal last
        if percent > last:
            last = percent
            report(percent)

    def wrap_stage(function, spans):
        @wraps(function)
        def wrapped(*args, **kwargs):
            ranges = iter(spans)

            def progress_bar(*bar_args, **bar_kwargs):
                bar = original_tqdm(*bar_args, **bar_kwargs)
                span = next(ranges, None)
                if span is None:
                    return bar
                start, end = span
                emit(start)

                class ProgressBar:
                    completed = 0

                    def __getattr__(self, name):
                        return getattr(bar, name)

                    def advance(self, count=1):
                        self.completed += count
                        if bar.total:
                            emit(
                                start
                                + int(
                                    (end - start) * min(self.completed / bar.total, 1)
                                )
                            )

                    def __iter__(self):
                        for item in bar:
                            yield item
                            self.advance()

                    def update(self, count=1):
                        result = bar.update(count)
                        self.advance(count)
                        return result

                    def __enter__(self):
                        bar.__enter__()
                        return self

                    def __exit__(self, *exc):
                        return bar.__exit__(*exc)

                return ProgressBar()

            module.tqdm = progress_bar
            try:
                with stage(function.__name__, cuda=True):
                    return function(*args, **kwargs)
            finally:
                module.tqdm = original_tqdm

        return wrapped

    # The pinned upstream uses one iterable per matching/preparation stage and
    # two explicit counters for coarse/fine optimization (lora_depth is off).
    stages = {
        "forward_mast3r": [(10, 32)],
        "prepare_canonical_data": [(32, 36)],
        "sparse_scene_optimizer": [(36, 50), (50, 58)],
    }
    try:
        for name, spans in stages.items():
            originals[name] = getattr(module, name)
            setattr(module, name, wrap_stage(originals[name], spans))
        yield
    finally:
        module.tqdm = original_tqdm
        for name, function in originals.items():
            setattr(module, name, function)


# Similarity values (4 bytes each) computed per step of the matching search.
MATCH_CELLS = 1 << 26


@contextmanager
def _fast_matching():
    """Speed up MASt3R's descriptor matching without modifying its checkout.

    Upstream finds each query's best match by walking the other image in
    8192-pixel blocks and merging the partial results one small GPU call at a
    time; that bookkeeping takes longer than the network itself. Scoring whole
    rows of queries at once gives the same matches in a fraction of the calls.
    Only the dot-product search used during alignment is replaced, and only
    the query side: the alignment discards the reverse direction.
    """
    import torch

    from mast3r import fast_nn

    original = fast_nn.bruteforce_reciprocal_nns

    @torch.no_grad()
    def nearest(A, B, device="cuda", block_size=None, dist="l2"):
        if dist != "dot" or len(A) == 0:
            return original(A, B, device=device, block_size=block_size, dist=dist)
        A = torch.as_tensor(A, device=device)
        B = torch.as_tensor(B, device=device)
        rows = max(1, MATCH_CELLS // len(B))
        best = [
            (A[start : start + rows] @ B.T).argmax(dim=1)
            for start in range(0, len(A), rows)
        ]
        return torch.cat(best).cpu().numpy(), None

    fast_nn.bruteforce_reciprocal_nns = nearest
    try:
        yield
    finally:
        fast_nn.bruteforce_reciprocal_nns = original


# --------------------------------------------------------------------------
# 1. Input images
# --------------------------------------------------------------------------


@timed("prepare_images")
def prepare_images(image_paths: Sequence[Path], work_dir: Path) -> list[str]:
    """Convert uploads to upright RGB JPEGs MASt3R can read (handles HEIC)."""
    from PIL import Image

    from photo_texture import open_upload, upright_rgb

    try:
        from pillow_heif import register_heif_opener

        register_heif_opener()
    except ImportError:
        log.warning("pillow-heif is not installed; HEIC/HEIF photos will fail")

    work_dir.mkdir(parents=True, exist_ok=True)
    prepared: list[str] = []
    for index, path in enumerate(image_paths, start=1):
        try:
            with open_upload(path) as source:
                # Phones store rotation in EXIF; bake it in so all views agree.
                upright = upright_rgb(source)
        except Image.DecompressionBombError as exc:
            log.warning("Photo %d is too large: %s", index, exc)
            raise ScanError(
                f"Photo {index} has too many pixels. Please take it at a lower"
                " resolution and try again."
            ) from None
        except (
            OSError,
            # Damaged PNG and HEIC files raise these.
            SyntaxError,
            ValueError,
            EOFError,
        ) as exc:
            # Pillow's own message names the file's path on the server.
            log.warning("Could not read photo %d: %s", index, exc)
            raise ScanError(
                f"Photo {index} could not be read. Please retake it and try again."
            ) from None
        upright.thumbnail((1600, 1600))  # plenty for a 512px model
        out_path = work_dir / f"{index:02d}.jpg"
        upright.save(out_path, "JPEG", quality=95)
        prepared.append(str(out_path))
    return prepared


# --------------------------------------------------------------------------
# 2. MASt3R: photos -> point cloud
# --------------------------------------------------------------------------

_model = None


def _import_mast3r() -> None:
    """MASt3R is a git clone (not a pip package), so put it on sys.path."""
    if not (MAST3R_DIR / "mast3r").is_dir():
        raise RuntimeError(
            "MASt3R is not installed. From the repo root run: "
            "git clone --recursive https://github.com/naver/mast3r.git worker/mast3r"
        )
    if not (MAST3R_DIR / "dust3r" / "dust3r").is_dir():
        raise RuntimeError(
            "MASt3R's dust3r submodule is missing. Run: "
            "git -C worker/mast3r submodule update --init --recursive"
        )
    if str(MAST3R_DIR) not in sys.path:
        sys.path.insert(0, str(MAST3R_DIR))
    import mast3r.utils.path_to_dust3r  # noqa: F401  (puts dust3r on sys.path)


def get_device() -> str:
    import torch

    if torch.cuda.is_available():
        return "cuda"
    log.warning("CUDA is not available; MASt3R will run on the CPU (very slow)")
    return "cpu"


@timed("load_model", cuda=True)
def load_model(device: str):
    """Load the MASt3R weights once and keep them for later jobs."""
    global _model
    if _model is None:
        _import_mast3r()
        from mast3r.model import AsymmetricMASt3R

        log.info(
            "Loading %s on %s (first run downloads the weights)...", MODEL_NAME, device
        )
        _model = AsymmetricMASt3R.from_pretrained(
            os.environ.get("SCAN_MODEL_PATH", MODEL_NAME)
        ).to(device)
        _model.eval()
    return _model


def _restore_hierarchy_distance() -> None:
    """Let MASt3R's alignment find SciPy's distance functions where it looks.

    MASt3R (worker/mast3r/mast3r/cloud_opt/sparse_ga.py) calls
    `scipy.cluster.hierarchy.distance.squareform`, which SciPy 1.18 no longer
    has: `distance` was only ever an import inside that module. It is put
    back from `scipy.spatial.distance`, where it lives, so MASt3R runs
    unchanged with any SciPy.
    """
    import scipy.cluster.hierarchy as hierarchy

    if not hasattr(hierarchy, "distance"):
        import scipy.spatial.distance

        hierarchy.distance = scipy.spatial.distance


@timed("reconstruction", cuda=True)
def reconstruct_point_cloud(
    image_files: list[str],
    cache_dir: Path,
    device: str,
    report: ProgressFn = _ignore_progress,
    *,
    photo_views: list | None = None,
    original_paths: Sequence[Path] | None = None,
    viewpoints: list | None = None,
) -> tuple[np.ndarray, np.ndarray]:
    """Run MASt3R on the photos. Returns (points Nx3, colours Nx3 in 0..1).

    When given, `photo_views` receives one camera record per photo for
    texturing, and `viewpoints` receives a single Nx3 array holding the
    position of the camera that saw each returned point.

    This follows the flow of worker/mast3r/mast3r/demo.py
    (get_reconstructed_scene + _convert_scene_output_to_glb). If a MASt3R
    update changes those APIs, that file is the reference to compare against.
    """
    subsample = reconstruction_subsample()
    model = load_model(device)

    from dust3r.cloud_opt.base_opt import clean_pointcloud
    from dust3r.utils.device import to_numpy
    from dust3r.utils.geometry import inv
    from dust3r.utils.image import load_images

    _restore_hierarchy_distance()
    from mast3r.cloud_opt import sparse_ga
    from mast3r.image_pairs import make_pairs

    images = load_images(image_files, size=IMAGE_SIZE, verbose=False)
    # Compare all pairs: uploads need not be ordered around the object.
    pairs = make_pairs(images, scene_graph="complete", prefilter=None, symmetrize=True)

    cache_dir.mkdir(parents=True, exist_ok=True)
    report(10)
    with _fast_matching(), _alignment_progress(sparse_ga, report):
        scene = sparse_ga.sparse_global_alignment(
            image_files,
            pairs,
            str(cache_dir),
            model,
            subsample=subsample,
            lr1=0.07,
            niter1=500,
            lr2=0.014,
            niter2=200,
            device=device,
            opt_depth=True,
            shared_intrinsics=False,
            matching_conf_thr=5.0,
        )

    check_camera_spread(to_numpy(scene.get_im_poses()))

    with stage("dense_points", cuda=True):
        # MASt3R's own cleaning (clean_depth=True), done here so that what it
        # made of each pixel before dropping any is kept as well: the mesher
        # takes back the pixels it dropped over a hair's difference.
        pts3d, _depthmaps, raw_confs = scene.get_dense_pts3d(
            clean_depth=False, subsample=subsample
        )
        confs = clean_pointcloud(
            raw_confs, scene.intrinsics, inv(scene.get_im_poses()), _depthmaps, pts3d
        )
        pts3d, _depthmaps, confs, raw_confs = to_numpy(
            (pts3d, _depthmaps, confs, raw_confs)
        )
    colours = to_numpy(scene.imgs)
    if photo_views is not None:
        from photo_texture import make_photo_views

        photo_views.extend(
            make_photo_views(
                image_files,
                original_paths or image_files,
                colours,
                to_numpy(scene.intrinsics),
                to_numpy(scene.get_im_poses()),
                _depthmaps,
                confs,
                IMAGE_SIZE,
                raw_confs,
            )
        )
    report(59)

    all_points, all_colours, cameras = fuse_views(
        pts3d, confs, colours, to_numpy(scene.get_im_poses())
    )
    if viewpoints is not None:
        viewpoints.append(cameras)
    return all_points, all_colours


def check_camera_spread(camera_to_world: Sequence[np.ndarray] | np.ndarray) -> None:
    """Fail a scan whose photos MASt3R could not place around the item.

    `camera_to_world` holds one 4x4 pose per photo. When the widest angle
    between any two photos' viewing directions is under
    MIN_VIEW_SPREAD_DEGREES, the player is told how to take the photos again.
    """
    axes = np.asarray(camera_to_world, dtype=np.float64)[:, :3, 2]
    axes /= np.linalg.norm(axes, axis=1, keepdims=True)
    spread = float(np.degrees(np.arccos(np.clip((axes @ axes.T).min(), -1.0, 1.0))))
    log.info("The photos' viewing directions span %.1f degrees", spread)
    if spread < MIN_VIEW_SPREAD_DEGREES:
        raise ScanError(
            "The photos could not be placed around the item: they all seem to "
            "look at it from the same side. Take them again all the way around "
            "it, with the whole item in every photo at about the same distance, "
            "on a surface with some pattern or other things nearby (plain "
            "carpet seen through clear glass is too hard to place)."
        )


def fuse_views(
    pts3d, confs, colours, camera_to_world
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Merge every view's confident points.

    Returns (points Nx3, colours Nx3 in 0..1, cameras Nx3). `cameras` is the
    position of the camera that saw each point, which later tells the mesher
    which side of the surface is the outside.
    """
    points: list[np.ndarray] = []
    rgb: list[np.ndarray] = []
    cameras: list[np.ndarray] = []
    for view_pts, view_conf, view_rgb, pose in zip(
        pts3d, confs, colours, camera_to_world, strict=True
    ):
        pts = np.asarray(view_pts).reshape(-1, 3)
        col = np.asarray(view_rgb).reshape(-1, 3)
        keep = np.asarray(view_conf).reshape(-1) > MIN_CONFIDENCE
        if not (len(pts) == len(col) == len(keep)):
            raise RuntimeError(
                "MASt3R returned points, colours and confidences of different "
                "sizes. Compare with worker/mast3r/mast3r/demo.py."
            )
        keep &= np.isfinite(pts).all(axis=1)
        points.append(pts[keep])
        rgb.append(col[keep])
        centre = np.asarray(pose, dtype=np.float32)[:3, 3]
        cameras.append(np.broadcast_to(centre, (int(keep.sum()), 3)))

    all_points = np.concatenate(points)
    all_colours = np.concatenate(rgb).astype(np.float64)
    if all_colours.size and all_colours.max() > 1.0:  # tolerate 0..255 input
        all_colours /= 255.0
    if len(all_points) < 1000:
        raise ScanError(
            "Too few 3D points were reconstructed. Try more photos with more "
            "overlap, even lighting and a non-shiny item."
        )
    return all_points, np.clip(all_colours, 0.0, 1.0), np.concatenate(cameras)


# --------------------------------------------------------------------------
# 3. Open3D: point cloud -> clean, light mesh
# --------------------------------------------------------------------------


def _extent(points: np.ndarray) -> float:
    """Size of a cloud, ignoring the stray 1% at either end of each axis."""
    low, high = np.percentile(points, [1, 99], axis=0)
    return float(np.linalg.norm(high - low))


def _find_support(
    pcd, voxel: float, least: float = SUPPORT_SHARE, cameras: np.ndarray | None = None
) -> tuple[np.ndarray, float] | None:
    """Find the table or floor the item stands on, if one dominates the scan.

    Returns (plane, cut). `plane` is (a, b, c, d) with a unit normal pointing
    from the surface towards the item, so `points @ plane[:3] + plane[3]` is the
    height above it. Everything up to `cut` belongs to the surface: a hard table
    is flat and loses very little, a carpet's pile needs more.

    The flat surface must hold more than `least` of the points. With `cameras`
    (Nx3 positions) it must also be one the photos were all taken from above,
    with next to nothing deep below it: the item's own flat side is neither.
    """
    import open3d as o3d

    # Keep scans of the same photos alike (threads still vary them a little).
    o3d.utility.random.seed(0)
    (a, b, c, d), _ = pcd.voxel_down_sample(voxel).segment_plane(
        distance_threshold=voxel * 3, ransac_n=3, num_iterations=2000
    )
    scale = float(np.linalg.norm([a, b, c]))
    normal, d = np.array([a, b, c]) / scale, d / scale
    points = np.asarray(pcd.points)
    height = points @ normal + d
    on_plane = np.abs(height) < voxel * 3
    if on_plane.mean() <= least:  # only if a big flat surface is most of the cloud
        return None

    # RANSAC fitted three points; refit to everything it explains.
    inliers = points[on_plane][:: max(1, int(on_plane.sum()) // 200_000)]
    centre = inliers.mean(axis=0)
    _, axes = np.linalg.eigh(np.cov((inliers - centre).T))
    refined = axes[:, 0] if axes[:, 0] @ normal >= 0 else -axes[:, 0]
    normal, d = refined, -float(refined @ centre)
    height = points @ normal + d
    if pcd.has_normals():
        # The photos show the surface from the side the item is on. Counting
        # points would get a thin item wrong: more of a floor that is not
        # quite flat can lie beyond it than there is of the item.
        towards = np.asarray(pcd.normals)[np.abs(height) < voxel * 3]
        flip = float(np.median(towards @ normal)) < 0
    else:
        above = height[np.abs(height) >= voxel * 3]
        flip = len(above) > 0 and np.median(above) < 0
    if flip:  # +normal points at the item
        normal, d, height = -normal, -d, -height
    if cameras is not None:
        # Below counts from a depth tied to what stands on the surface: a
        # glossy table mirrors the item into a shallow layer under it (and a
        # black one is measured a little deep), while the rest of an item
        # whose own top this is reaches far down.
        above = height[height > voxel * 3]
        tall = float(np.percentile(above, 95)) if len(above) else 0.0
        deep = max(voxel * 3, SUPPORT_BELOW_DEPTH * tall)
        if (
            np.mean(cameras @ normal + d > 0) < 0.95
            or np.mean(height < -deep) > SUPPORT_BELOW
        ):
            return None

    near = height[np.abs(height) < voxel * 3]
    middle = float(np.median(near))
    spread = 1.4826 * float(np.median(np.abs(near - middle)))  # robust sigma
    cut = float(np.clip(5 * spread, voxel, voxel * 3))
    log.info(
        "Removing support plane (%.0f%% of points, roughness %.2f voxels, cut %.2f)",
        on_plane.mean() * 100,
        spread / voxel,
        cut / voxel,
    )
    return np.array([*normal, d - middle]), cut


def _footprint(uv: np.ndarray, cell: float) -> np.ndarray:
    """Grid points (Mx2) covering the outline that `uv` (Nx2) traces on the table.

    A convex hull of the raw points reaches out to every stray point near the
    floor and gives the item a brim. Rasterising first lets thin spurs and
    loose fragments be dropped; the hull is only the fallback for outlines
    that are not closed (a side the camera never saw).
    """
    from scipy import ndimage
    from scipy.spatial import Delaunay

    pad = 4
    cell = max(cell, float(np.ptp(uv, axis=0).max()) / 2000)  # bound the grid
    origin = uv.min(axis=0) - pad * cell
    index = np.floor((uv - origin) / cell).astype(int)
    grid = np.zeros(index.max(axis=0) + pad + 1, dtype=bool)
    grid[index[:, 0], index[:, 1]] = True

    # A full 3x3 neighbourhood: the default cross cannot bridge a gap in a line
    # one cell thick, which is what a sparsely sampled edge rasterises to.
    outline = ndimage.binary_closing(
        grid, structure=np.ones((3, 3), bool), iterations=2
    )
    solid = ndimage.binary_fill_holes(outline)
    core = ndimage.binary_opening(solid, iterations=3)
    labels, count = ndimage.label(core)
    if count and core.sum() >= 0.5 * solid.sum():
        sizes = ndimage.sum(core, labels, range(1, count + 1))
        cells = np.argwhere(labels == 1 + int(np.argmax(sizes)))
    else:
        labels, count = ndimage.label(outline)
        sizes = ndimage.sum(outline, labels, range(1, count + 1))
        large = 1 + np.flatnonzero(sizes >= 0.05 * outline.sum())
        corners = np.argwhere(np.isin(labels, large))
        if len(corners) < 3:
            return np.empty((0, 2))
        try:
            hull = Delaunay(corners)
        except Exception:  # noqa: BLE001 - degenerate (collinear) outline
            return np.empty((0, 2))
        every = np.argwhere(np.ones_like(grid))
        cells = every[hull.find_simplex(every) >= 0]
    return origin + (cells + 0.5) * cell


def _close_bottom(pcd, plane: np.ndarray, level: float, voxel: float):
    """Add points across the item's footprint on the support surface.

    The camera never sees the underside, so without this Poisson leaves the
    bottom open or bulges out below the item.
    """
    import open3d as o3d

    normal, d = plane[:3], float(plane[3])
    pts = np.asarray(pcd.points)
    height = pts @ normal + d
    low_part = height <= np.percentile(height, 25)
    base = pts[low_part]
    base_colour = np.asarray(pcd.colors)[low_part].mean(axis=0)

    # 2D coordinates on the plane.
    u = np.cross(normal, [1.0, 0.0, 0.0] if abs(normal[0]) < 0.9 else [0.0, 1.0, 0.0])
    u /= np.linalg.norm(u)
    v = np.cross(normal, u)
    grid = _footprint(np.column_stack([base @ u, base @ v]), voxel)
    if len(grid) == 0:
        return pcd

    origin = -d * normal  # a point on the plane
    fill = origin + grid[:, :1] * u + grid[:, 1:] * v + level * normal
    log.info("Closing the bottom with %d points", len(fill))

    bottom = o3d.geometry.PointCloud()
    bottom.points = o3d.utility.Vector3dVector(fill)
    bottom.colors = o3d.utility.Vector3dVector(np.tile(base_colour, (len(fill), 1)))
    if pcd.has_normals():  # the underside is "seen" from below
        bottom.normals = o3d.utility.Vector3dVector(np.tile(-normal, (len(fill), 1)))
    return pcd + bottom


def _rotation_between(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """3x3 rotation taking unit vector a onto unit vector b."""
    c = float(a @ b)
    if c < -0.999999:  # opposite directions: turn 180 degrees about any perpendicular
        axis = np.cross(a, [1.0, 0.0, 0.0])
        if np.linalg.norm(axis) < 1e-6:
            axis = np.cross(a, [0.0, 1.0, 0.0])
        axis /= np.linalg.norm(axis)
        return 2.0 * np.outer(axis, axis) - np.eye(3)
    x, y, z = np.cross(a, b)
    skew = np.array([[0.0, -z, y], [z, 0.0, -x], [-y, x, 0.0]])
    return np.eye(3) + skew + skew @ skew / (1.0 + c)


def _largest_flat_face_up(vertices: np.ndarray) -> np.ndarray | None:
    """Fallback when no table was found: treat the biggest flat face as the bottom.

    Returns the unit vector pointing from that face towards the item, or None
    if the item has no clearly flat face (a sphere, say).
    """
    import open3d as o3d

    cloud = o3d.geometry.PointCloud()
    cloud.points = o3d.utility.Vector3dVector(vertices)
    size = float(np.linalg.norm(vertices.max(axis=0) - vertices.min(axis=0)))
    (a, b, c, d), inliers = cloud.segment_plane(
        distance_threshold=size / 150, ransac_n=3, num_iterations=1000
    )
    if len(inliers) < 0.15 * len(vertices):
        return None
    normal = np.array([a, b, c]) / np.linalg.norm([a, b, c])
    return normal if vertices.mean(axis=0) @ normal + d >= 0 else -normal


def _camera_up(photo_views) -> np.ndarray | None:
    """Up as the photos had it, or None if they do not agree on it.

    Each photo's sideways direction (its camera's x axis) is level when the
    phone is held upright, whatever its tilt, so up is the direction square to
    all of them, signed to match the photos' own up (their camera's -y axis).
    See CAMERA_UP_FLATNESS.
    """
    if not photo_views or len(photo_views) < 3:
        return None
    poses = np.array(
        [
            np.linalg.inv(np.asarray(v["world_to_camera"], np.float64))
            for v in photo_views
        ]
    )
    sideways, photo_up = poses[:, :3, 0], -poses[:, :3, 1]
    values, vectors = np.linalg.eigh(sideways.T @ sideways)
    if values[0] > CAMERA_UP_FLATNESS * values[1]:
        return None
    up = vectors[:, 0]
    return up if up @ photo_up.sum(axis=0) >= 0 else -up


def _stand_on_bottom(
    vertices: np.ndarray,
    support: np.ndarray | None,
    companion: np.ndarray | None = None,
    photo_views=None,
) -> np.ndarray:
    """Turn the item so its bottom faces down, rest it on y=0, centre it in x/z.

    glTF is Y-up. The bottom is the table the item stood on if we found one,
    otherwise down as the photos had it, otherwise the item's biggest flat face.
    """
    up = None
    if support is not None:
        normal = support[:3] / np.linalg.norm(support[:3])
        up = normal if vertices.mean(axis=0) @ normal + support[3] >= 0 else -normal
    else:
        up = _camera_up(photo_views)
        if up is not None:
            log.info("No table to stand the item on; up is the photos' up")
        else:
            up = _largest_flat_face_up(vertices)

    if up is not None:
        rotation = _rotation_between(up, np.array([0.0, 1.0, 0.0])).T
        vertices = vertices @ rotation
        if companion is not None:
            companion[:] = companion @ rotation
        low, high = vertices.min(axis=0), vertices.max(axis=0)
        shift = np.array([(low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2])
    else:
        shift = vertices.mean(axis=0)  # nothing flat to rest on: just centre it
    if companion is not None:
        companion -= shift
    return vertices - shift


def _rim_loops(triangles: np.ndarray, n: int) -> list[list[int]]:
    """Closed loops of vertex ids around every opening in the mesh.

    A rim edge has a triangle on one side only. Each loop follows those edges
    in the direction their triangle winds, so a loop can be capped consistently.
    """
    edges = np.concatenate(
        [triangles[:, [0, 1]], triangles[:, [1, 2]], triangles[:, [2, 0]]]
    )
    forward = edges[:, 0] * n + edges[:, 1]
    backward = edges[:, 1] * n + edges[:, 0]
    rim = edges[~np.isin(backward, forward)]

    following: dict[int, list[int]] = {}
    for a, b in rim.tolist():
        following.setdefault(a, []).append(b)
    loops: list[list[int]] = []
    for start in list(following):
        while following.get(start):
            loop, current = [start], following[start].pop()
            while current != start and following.get(current):
                loop.append(current)
                current = following[current].pop()
            if current == start and len(loop) >= 3:
                loops.append(loop)
    return loops


def _close_holes(
    vertices: np.ndarray,
    triangles: np.ndarray,
    colours: np.ndarray,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Patch every hole and drop unused vertices.

    Each hole gets a fan of triangles around a new point at its centre, coloured
    like the hole's rim.
    """
    vertices = np.asarray(vertices, dtype=np.float64)
    triangles = np.asarray(triangles, dtype=np.int64)
    colours = np.asarray(colours, dtype=np.float64)
    n = len(vertices)

    new_vertices: list[np.ndarray] = []
    new_colours: list[np.ndarray] = []
    new_triangles: list[tuple[int, int, int]] = []
    loops = _rim_loops(triangles, n)
    next_index = n
    for loop in loops:
        new_vertices.append(vertices[loop].mean(axis=0))
        new_colours.append(colours[loop].mean(axis=0))
        # Reversed edge direction keeps the new triangles facing the same way.
        new_triangles.extend(
            (b, a, next_index) for a, b in zip(loop, loop[1:] + loop[:1], strict=True)
        )
        next_index += 1
    if loops:
        log.info("Patched %d hole(s)", len(loops))

    if new_vertices:
        vertices = np.vstack([vertices, new_vertices])
        colours = np.vstack([colours, new_colours])
        triangles = np.vstack([triangles, np.array(new_triangles, dtype=np.int64)])

    used = np.unique(triangles)  # drops stray vertices no triangle uses
    remap = np.full(len(vertices), -1, dtype=np.int64)
    remap[used] = np.arange(len(used))
    return vertices[used], remap[triangles], colours[used]


def _smooth_vertices(
    vertices: np.ndarray,
    triangles: np.ndarray,
    iterations: int,
    lam: float = 0.5,
    mu: float = -0.53,
) -> np.ndarray:
    """Taubin smoothing on the finished mesh.

    Each pass nudges every vertex towards the average of its neighbours, then
    slightly back out so the model doesn't shrink. Evens out jagged vertices.
    """
    if iterations <= 0:
        return vertices
    from scipy import sparse

    n = len(vertices)
    edges = np.concatenate(
        [triangles[:, [0, 1]], triangles[:, [1, 2]], triangles[:, [2, 0]]]
    )
    # Each edge in both directions, so neighbours are symmetric (this also
    # covers open boundaries, where only one triangle has the edge).
    a = np.concatenate([edges[:, 0], edges[:, 1]])
    b = np.concatenate([edges[:, 1], edges[:, 0]])
    adjacency = sparse.coo_matrix((np.ones(len(a)), (a, b)), shape=(n, n)).tocsr()
    adjacency.data[:] = 1.0  # an edge shared by two triangles was counted twice
    degree = np.maximum(np.asarray(adjacency.sum(axis=1)).ravel(), 1.0)
    average = sparse.diags(1.0 / degree) @ adjacency  # mean of each vertex's neighbours

    smoothed = np.array(vertices, dtype=np.float64)
    for _ in range(iterations):
        for factor in (lam, mu):
            smoothed += factor * (average @ smoothed - smoothed)
    return smoothed


def _flatten_noise(
    vertices: np.ndarray, triangles: np.ndarray, passes: int
) -> np.ndarray:
    """Even out a noisy surface while keeping its edges.

    Bilateral normal filtering: every face takes the average direction of the
    faces around it, counting those that point elsewhere (across an edge) for
    next to nothing, and the vertices then move to fit the new directions.
    """
    if passes <= 0 or len(triangles) == 0:
        return vertices
    from scipy import sparse

    vertices = np.array(vertices, dtype=np.float64)
    triangles = np.asarray(triangles, dtype=np.int64)
    count = len(triangles)
    touches = sparse.csr_matrix(
        (np.ones(3 * count), (triangles.ravel(), np.repeat(np.arange(count), 3))),
        shape=(len(vertices), count),
    )
    pairs = (touches.T @ touches).tocsr()  # faces that share a vertex
    row = np.repeat(np.arange(count), np.diff(pairs.indptr))
    column = pairs.indices

    corners = vertices[triangles]
    normals = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    length = np.linalg.norm(normals, axis=1)
    normals /= np.maximum(length, 1e-20)[:, None]
    centres = corners.mean(axis=1)
    apart = ((centres[row] - centres[column]) ** 2).sum(axis=1)
    reach = max(float(np.sqrt(apart[row != column]).mean()), 1e-20)
    near = length[column] * np.exp(-apart / (2 * reach**2))
    for _ in range(passes):
        turn = ((normals[row] - normals[column]) ** 2).sum(axis=1)
        pairs.data = near * np.exp(-turn / (2 * FLATTEN_ANGLE**2))
        normals = pairs @ normals
        normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-20)

    faces_at = np.maximum(np.asarray(touches.sum(axis=1)), 1.0)
    for _ in range(FLATTEN_VERTEX_PASSES):
        corners = vertices[triangles]
        # How far each corner is from its face's plane, turned the new way.
        off = np.einsum(
            "fcx,fx->fc", corners.mean(axis=1, keepdims=True) - corners, normals
        )
        moves = (off[:, :, None] * normals[:, None, :]).reshape(-1, 3)
        total = np.column_stack(
            [
                np.bincount(triangles.ravel(), moves[:, axis], len(vertices))
                for axis in range(3)
            ]
        )
        vertices += total / faces_at
    return vertices


def _unfold_flat_areas(
    vertices: np.ndarray, triangles: np.ndarray, iterations: int = 40
) -> np.ndarray:
    """Spread out the vertices inside perfectly flat areas.

    Simplifying a flat face (the cut-off underside, say) costs nothing wherever
    a vertex goes, so some triangles end up folded over their neighbours and
    face the wrong way. Moving each vertex that lies inside a flat area to the
    middle of its neighbours pulls those folds open, and cannot leave the plane.
    """
    from scipy import sparse

    n = len(vertices)
    corners = vertices[triangles]
    normals = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-20)
    # A vertex is inside a flat area when all its triangles share one plane,
    # facing either way: the sum of n n^T then has a single direction.
    spread = np.zeros((n, 3, 3))
    outer = normals[:, :, None] * normals[:, None, :]
    for corner in range(3):
        np.add.at(spread, triangles[:, corner], outer)
    values = np.linalg.eigvalsh(spread)
    flat = values[:, 2] > 0.9995 * np.maximum(values.sum(axis=1), 1e-20)
    if not flat.any():
        return vertices

    edges = np.concatenate(
        [triangles[:, [0, 1]], triangles[:, [1, 2]], triangles[:, [2, 0]]]
    )
    a = np.concatenate([edges[:, 0], edges[:, 1]])
    b = np.concatenate([edges[:, 1], edges[:, 0]])
    adjacency = sparse.coo_matrix((np.ones(len(a)), (a, b)), shape=(n, n)).tocsr()
    adjacency.data[:] = 1.0
    degree = np.maximum(np.asarray(adjacency.sum(axis=1)).ravel(), 1.0)
    average = sparse.diags(1.0 / degree) @ adjacency
    relaxed = np.array(vertices, dtype=np.float64)
    for _ in range(iterations):
        relaxed[flat] = (average @ relaxed)[flat]
    return relaxed


def _in_frame(points: np.ndarray, photo_views) -> tuple[np.ndarray, np.ndarray]:
    """Per point: the share of the photos that have it in frame, and how near
    the middle of the frame it is in them (1 at the centre, 0 at the border or
    outside), averaged over all photos."""
    share, central = np.zeros(len(points)), np.zeros(len(points))
    for view in photo_views:
        rows, columns = view["depth"].shape
        K = np.asarray(view["K"], dtype=np.float64)
        pose = np.asarray(view["world_to_camera"], dtype=np.float64)
        camera = points @ pose[:3, :3].T + pose[:3, 3]
        z = np.maximum(camera[:, 2], 1e-12)
        x = np.abs((K[0, 0] * camera[:, 0] / z + K[0, 2]) / columns * 2 - 1)
        y = np.abs((K[1, 1] * camera[:, 1] / z + K[1, 2]) / rows * 2 - 1)
        inside = (camera[:, 2] > 0) & (x < 1) & (y < 1)
        share += inside
        central += inside * np.clip(1 - np.maximum(x, y), 0.0, 1.0)
    return share / len(photo_views), central / len(photo_views)


def _outlined(points: np.ndarray, photo_views) -> np.ndarray:
    """Per point: of the outlined photos that have it in frame, the share
    whose outline of the item covers it. 0 where no such photo shows it."""
    shown, covered = np.zeros(len(points)), np.zeros(len(points))
    for view in photo_views:
        if "mask" not in view:
            continue
        rows, columns = view["depth"].shape
        K = np.asarray(view["K"], dtype=np.float64)
        pose = np.asarray(view["world_to_camera"], dtype=np.float64)
        camera = points @ pose[:3, :3].T + pose[:3, 3]
        z = np.maximum(camera[:, 2], 1e-12)
        x = np.rint(K[0, 0] * camera[:, 0] / z + K[0, 2]).astype(np.int64)
        y = np.rint(K[1, 1] * camera[:, 1] / z + K[1, 2]).astype(np.int64)
        inside = (camera[:, 2] > 0) & (x >= 0) & (x < columns) & (y >= 0) & (y < rows)
        shown += inside
        covered[inside] += view["mask"][y[inside], x[inside]] >= 0.5
    return covered / np.maximum(shown, 1)


def _well_outlined(points: np.ndarray, photo_views) -> np.ndarray:
    """Which points lie well inside the item's outline in about every photo.

    An outline a pixel too wide takes in some of the floor beside the item.
    Falls back to all of the item's points when that leaves few.
    """
    from scipy import ndimage

    inner = [
        {
            **view,
            "mask": ndimage.grey_erosion(view["mask"], size=2 * OUTLINE_INNER + 1),
        }
        if "mask" in view
        else view
        for view in photo_views
    ]
    own = _outlined(points, inner) >= OUTLINED_WELL
    return own if own.sum() >= 500 else _outlined(points, photo_views) >= OUTLINED


def _misplaced_photos(points: np.ndarray, photo_views) -> list[int]:
    """Indexes of the outlined photos whose outline misses the item.

    Each photo is checked against the item as the other photos outline it: a
    photo in the right place has nearly all of it inside its own outline,
    wherever it was taken from, since an outline covers the hidden side too.
    """
    from scipy import ndimage

    outlined = [i for i, view in enumerate(photo_views) if "mask" in view]
    if len(outlined) < 4:
        return []
    if len(points) > MISPLACED_SAMPLE:
        rng = np.random.default_rng(0)
        points = points[rng.choice(len(points), MISPLACED_SAMPLE, replace=False)]
    misplaced = []
    for index in outlined:
        view = photo_views[index]
        kept = np.mean(np.asarray(view["confidence"]) > MIN_CONFIDENCE)
        if kept >= MISPLACED_KEPT:
            continue
        others = [photo_views[i] for i in outlined if i != index]
        item = points[_outlined(points, others) >= OUTLINED]
        rows, columns = view["depth"].shape
        K = np.asarray(view["K"], dtype=np.float64)
        pose = np.asarray(view["world_to_camera"], dtype=np.float64)
        camera = item @ pose[:3, :3].T + pose[:3, 3]
        z = np.maximum(camera[:, 2], 1e-12)
        x = np.rint(K[0, 0] * camera[:, 0] / z + K[0, 2]).astype(np.int64)
        y = np.rint(K[1, 1] * camera[:, 1] / z + K[1, 2]).astype(np.int64)
        inside = (camera[:, 2] > 0) & (x >= 0) & (x < columns) & (y >= 0) & (y < rows)
        if inside.sum() < 100:
            continue
        mask = ndimage.binary_dilation(
            np.asarray(view["mask"]) >= 0.5, iterations=MISPLACED_GROW
        )
        if mask[y[inside], x[inside]].mean() < MISPLACED_OUTLINE:
            misplaced.append(index)
    # Too many disagreeing photos means the scan, not one photo, is off.
    if len(outlined) - len(misplaced) < 3 or len(misplaced) * 2 > len(outlined):
        return []
    return misplaced


def _drop_misplaced_photos(points, colours, photo_views, viewpoints):
    """Leave out the photos MASt3R placed wrongly, and the points they gave."""
    misplaced = _misplaced_photos(np.asarray(points), photo_views)
    if not misplaced:
        return points, colours, photo_views, viewpoints
    log.info(
        "Leaving out photo(s) %s: their outline does not match where the "
        "other photos place the item",
        [i + 1 for i in misplaced],
    )
    if viewpoints is not None:
        viewpoints = np.asarray(viewpoints)
        keep = np.ones(len(viewpoints), dtype=bool)
        for index in misplaced:
            pose = np.linalg.inv(np.asarray(photo_views[index]["world_to_camera"]))
            keep &= ~np.all(np.isclose(viewpoints, pose[:3, 3], atol=1e-5), axis=1)
        points, colours, viewpoints = (
            np.asarray(points)[keep],
            np.asarray(colours)[keep],
            viewpoints[keep],
        )
    photo_views = [view for i, view in enumerate(photo_views) if i not in misplaced]
    return points, colours, photo_views, viewpoints


def _item_cluster(pcd, voxel: float, photo_views=None):
    """Drop stray dots, then keep one connected blob of points: the one the
    photos outline or look at, or the biggest when the photos are not known."""
    outlines = bool(photo_views) and any("mask" in view for view in photo_views)
    if outlines:
        # The outlines say which points are the item, however much else of
        # the scene the photos caught and wherever the item is in them.
        item = np.where(_outlined(np.asarray(pcd.points), photo_views) >= OUTLINED)[0]
        if len(item) >= 100:
            pcd = pcd.select_by_index(item)
        else:
            outlines = False
    pcd, _ = pcd.remove_statistical_outlier(nb_neighbors=20, std_ratio=2.0)
    labels = np.asarray(pcd.cluster_dbscan(eps=voxel * 4, min_points=20))
    if labels.size and labels.max() >= 0:
        blobs = labels >= 0
        weights = None
        if photo_views and not outlines:
            # Whatever else is left of the scene is off to the side in most
            # photos, however much of it there is.
            weights = _in_frame(np.asarray(pcd.points), photo_views)[1][blobs] ** 2
        item = np.bincount(labels[blobs], weights=weights).argmax()
        pcd = pcd.select_by_index(np.where(labels == item)[0])
    return pcd


def _support_beside_item(
    pcd, voxel, photo_views, least=SUPPORT_SHARE, cameras=None
) -> tuple[np.ndarray, float, float | None] | None:
    """_find_support for an outlined item: (plane, cut, rise).

    `rise` is None, or for an item that lies flat how far the surface it lies
    on is above the plane, which is then below all of the item.

    The surface under an item that lies flat is looked for again in what lies
    outside the outlines, and cut below the item; one that is the item itself
    is turned down. Without outlines this is _find_support as
    it is.
    """
    found = _find_support(pcd, voxel, least, cameras)
    if found is None:
        return None
    if not any("mask" in view for view in photo_views or []):
        return *found, None
    points = np.asarray(pcd.points)
    if len(points) > SUPPORT_SAMPLE:
        rng = np.random.default_rng(0)
        chosen = np.sort(rng.choice(len(points), SUPPORT_SAMPLE, replace=False))
    else:
        chosen = np.arange(len(points))
    points = points[chosen]
    of_item = _outlined(points, photo_views) >= OUTLINED
    if of_item.sum() < 100:
        return *found, None

    def heights(support) -> np.ndarray:
        return points[of_item] @ support[0][:3] + support[0][3]

    def lies_flat(support) -> bool:
        normal = support[0][:3]
        across = points[of_item] - np.outer(points[of_item] @ normal, normal)
        spread = np.linalg.eigh(np.cov(across.T))[1][:, 1:]
        low, high = np.percentile(across @ spread, [2, 98], axis=0)
        width = float(np.linalg.norm(high - low))
        return float(np.percentile(heights(support), 95)) <= FLAT_ITEM * width

    def under(support):
        """The same surface, moved down to just below the item."""
        lowest = float(np.percentile(heights(support), FLAT_ITEM_LOWEST))
        rise = max(0.0, FLAT_ITEM_BELOW * voxel - lowest)
        plane = support[0].copy()
        plane[3] += rise
        return plane, 0.0, rise

    if not lies_flat(found):
        return *found, None
    # Lying flat, the item also pulls the surface found towards itself: look
    # again at only what lies beside it.
    log.info("The item lies flat on the surface found; looking beside it")
    beside = np.flatnonzero(~of_item)
    if len(beside) >= 1000:
        again = _find_support(
            pcd.select_by_index(chosen[beside]), voxel, least, cameras
        )
        if again is not None:
            if not lies_flat(again):
                return *again, None  # what was found was the item's own face
            if np.median(heights(again)) >= -FLAT_ITEM_SUNK * again[1]:
                return under(again)
    if np.mean(heights(found) <= found[1]) <= SUPPORT_TAKES_ITEM:
        return under(found)
    log.info("No surface under the item; going by its outlines alone")
    return None


# For the player, as ScanErrors.
NOTHING_ABOVE_SUPPORT = (
    "The item could not be told apart from the surface it is on. Take the "
    "photos again from a lower angle, with the item standing up if it can."
)
TOO_LITTLE_OF_ITEM = (
    "Too little of the item could be reconstructed. Take the photos again from "
    "closer by, with more overlap between them and even lighting."
)


def _locate_item(pcd, photo_views=None):
    """Find the item in a scan.

    Returns (points without the item's table or floor, the item's points
    thinned out, support plane or None, height the support was cut at, rise
    of a flat item (see _support_beside_item), voxel).
    """
    points = np.asarray(pcd.points)
    # Pick sizes relative to the cloud, because MASt3R's scale varies per scan.
    voxel = _extent(points) / 300
    if voxel <= 0:
        raise RuntimeError("The reconstructed point cloud has no extent")

    support = None  # plane of the table, if we cut one away
    level, rise = 0.0, None
    found = _support_beside_item(pcd, voxel, photo_views)
    if found is None and photo_views:
        # No table or floor dominates the scan: the item is in a room, on a
        # shelf, on a hanger. Go by the part of the scan the photos look at.
        looked_at = np.where(_in_frame(points, photo_views)[0] >= LOOKED_AT)[0]
        if 500 <= len(looked_at) < len(points):
            log.info(
                "No surface dominates the scan; keeping the %.0f%% of it most photos look at",
                100 * len(looked_at) / len(points),
            )
            pcd, points = pcd.select_by_index(looked_at), points[looked_at]
            voxel = _extent(points) / 300
            if voxel <= 0:
                raise RuntimeError("The reconstructed point cloud has no extent")
            cameras = np.array(
                [np.linalg.inv(view["world_to_camera"])[:3, 3] for view in photo_views]
            )
            found = _support_beside_item(
                pcd, voxel, photo_views, SUPPORT_SHARE_LOOKED_AT, cameras
            )
    if found is not None:
        support, level, rise = found
        height = points @ support[:3] + support[3]
        pcd = pcd.select_by_index(np.where(height > level)[0])
        if len(pcd.points) < 500:
            raise ScanError(NOTHING_ABOVE_SUPPORT)
        voxel = _extent(np.asarray(pcd.points)) / 300
        if voxel <= 0:
            raise ScanError(NOTHING_ABOVE_SUPPORT)

    # Find the item at scene scale first. What is left of the scene around it
    # (far floor, background) would otherwise decide how finely it is sampled.
    log.info("Cleaning %d points (voxel %.5f)...", len(pcd.points), voxel)
    item = _item_cluster(pcd.voxel_down_sample(voxel), voxel, photo_views)
    return pcd, item, support, level, rise, voxel


@timed("build_mesh")
def build_mesh(
    points: np.ndarray,
    colours: np.ndarray,
    report: ProgressFn = _ignore_progress,
    *,
    dense: dict | None = None,
    photo_views=None,
    device="cpu",
    viewpoints: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Returns (vertices Nx3, triangles Mx3, vertex colours Nx3 in 0..1).

    `viewpoints` (Nx3) is the camera position each point was seen from. With it
    the surface is oriented by what the cameras saw, which also gets hollows
    (a bowl, an open box) right; without it the item is assumed to be compact.
    """
    import open3d as o3d

    points = np.asarray(points, dtype=np.float64)
    pcd = o3d.geometry.PointCloud()
    pcd.points = o3d.utility.Vector3dVector(points)
    pcd.colors = o3d.utility.Vector3dVector(colours.astype(np.float64))
    if viewpoints is not None:
        # Carry the direction to the camera in the normal slot: it survives
        # downsampling (averaged per voxel) and every later selection.
        towards = np.asarray(viewpoints, dtype=np.float64) - points
        towards /= np.maximum(np.linalg.norm(towards, axis=1, keepdims=True), 1e-12)
        pcd.normals = o3d.utility.Vector3dVector(towards)

    scan = pcd
    pcd, item, support, level, rise, voxel = _locate_item(scan, photo_views)
    corners = np.asarray(item.points)
    size = float(np.linalg.norm(np.ptp(corners, axis=0))) if len(corners) else 0.0
    if photo_views and 0 < len(corners) < ITEM_POINTS:
        # A small item in a wide scene is a handful of points at the scene's
        # scale, and a floor that MASt3R made slightly domed is not where the
        # scene's flat one is under it. Look again at the item with only the
        # floor around it.
        low, high = corners.min(axis=0) - size, corners.max(axis=0) + size
        near = np.where(((points >= low) & (points <= high)).all(axis=1))[0]
        log.info(
            "The item is small in the scan (%d points); looking again at the %.0f%% around it",
            len(corners),
            100 * len(near) / len(points),
        )
        if len(near) >= 500:
            # So close up, a flat item's own face can pass for the table and be
            # cut away. The item has been found already, so that is no failure.
            try:
                again = _locate_item(scan.select_by_index(near), photo_views)
            except RuntimeError as exc:
                log.warning("Looking again failed (%s); keeping the first look", exc)
                again = None
            if again is not None and len(again[1].points) > len(corners):
                pcd, item, support, level, rise, voxel = again
    if len(item.points) < 500:
        raise ScanError(TOO_LITTLE_OF_ITEM)
    report(61)
    corners = np.asarray(item.points)
    low, high = corners.min(axis=0) - voxel * 2, corners.max(axis=0) + voxel * 2
    raw = np.asarray(pcd.points)
    pcd = pcd.select_by_index(np.where(((raw >= low) & (raw <= high)).all(axis=1))[0])
    mesh = None
    if photo_views and MESHER == "carve":
        mesh = _carve_mesh(pcd, corners, support, level, photo_views, device, rise)
    if mesh is None:
        mesh = _poisson_mesh(pcd, corners, support, level, report)
    report(80)
    if dense is not None and support is not None:
        dense["floor"] = (support, level)  # for texturing: what is not the item
    return _finish_mesh(mesh, support, dense, report, photo_views)


def _flat_profile(local, cell, surface):
    """Heights of a flat item's underside and of its face, as a function of
    grid x and y.

    `local` are the item's points in grid coordinates (height last), `surface`
    the height of what it lies on. The underside is level, but lower where the
    face dips to it, so that it is never cut open.
    """
    from scipy import ndimage

    level = min(surface, float(np.percentile(local[:, 2], UNDERSIDE_LEVEL)))
    patch = UNDERSIDE_PATCH * cell
    low = local[:, :2].min(axis=0)
    at = ((local[:, :2] - low) / patch).astype(int)
    shape = tuple(at.max(axis=0) + 1)
    index = np.ravel_multi_index(at.T, shape)
    count = np.bincount(index, minlength=np.prod(shape)).reshape(shape)
    height = np.bincount(index, local[:, 2], np.prod(shape)).reshape(shape)
    height = np.divide(height, count, out=np.zeros(shape), where=count > 0)
    # Patches without points go by the nearest one that has some.
    nearest = ndimage.distance_transform_edt(
        count == 0, return_distances=False, return_indices=True
    )
    height = height[tuple(nearest)]
    # The lowest and highest of the patches around, so slopes between them
    # stay covered.
    under = np.minimum(level, height - UNDERSIDE_CELLS * cell)
    under = ndimage.minimum_filter(under, 3, mode="nearest")
    face = ndimage.maximum_filter(height, 3, mode="nearest") + FACE_CELLS * cell

    def at_points(x, y):
        where = [(x - low[0]) / patch - 0.5, (y - low[1]) / patch - 0.5]
        return tuple(
            ndimage.map_coordinates(side, where, order=1, mode="nearest")
            for side in (under, face)
        )

    return at_points


def _carve_mesh(pcd, corners, support, level, photo_views, device, rise=None):
    """Surface of the space no photo saw through (see volume.py).

    Returns None when the photos' depths contradict each other so much that
    little of the item is left, so the caller can fall back to the points.
    """
    import open3d as o3d
    from scipy.spatial import cKDTree

    from volume import carve_field, extract_surface

    frame, floor = np.eye(3), None
    if support is not None:
        # Lay the grid on the table, so its last axis is height above it.
        normal = support[:3]
        u = np.cross(
            normal, [1.0, 0.0, 0.0] if abs(normal[0]) < 0.9 else [0.0, 1.0, 0.0]
        )
        u /= np.linalg.norm(u)
        frame = np.stack([u, np.cross(normal, u), normal])
        floor = level - float(support[3])
    local = corners @ frame.T
    cell = float(np.linalg.norm(np.ptp(local, axis=0))) / CARVE_CELLS
    low, high = local.min(axis=0) - 3 * cell, local.max(axis=0) + 3 * cell
    if floor is not None:
        low[2] = floor - cell
    profile = None if rise is None else _flat_profile(local, cell, floor + rise)
    field, origin = carve_field(
        photo_views,
        frame,
        low,
        high,
        cell,
        device,
        floor,
        profile,
        extent=local if floor is None else None,
    )
    vertices, triangles = extract_surface(field, origin, cell, frame)
    log.info(
        "Carved a %s grid (cell %.5f) into %d triangles",
        "x".join(str(n) for n in field.shape),
        cell,
        len(triangles),
    )
    mesh = o3d.geometry.TriangleMesh()
    mesh.vertices = o3d.utility.Vector3dVector(vertices)
    mesh.triangles = o3d.utility.Vector3iVector(triangles)
    if len(triangles):
        clusters, sizes, _ = mesh.cluster_connected_triangles()
        clusters, sizes = np.asarray(clusters), np.asarray(sizes)
        if len(sizes) > 1:
            mesh.remove_triangles_by_mask(clusters != sizes.argmax())
            mesh.remove_unreferenced_vertices()
        vertices = np.asarray(mesh.vertices)
    size = float(np.linalg.norm(np.ptp(vertices, axis=0))) if len(vertices) else 0.0
    if size < 0.5 * float(np.linalg.norm(np.ptp(corners, axis=0))):
        log.warning("The photos' depths contradict each other; using the points alone")
        return None
    points, colours = np.asarray(pcd.points), np.asarray(pcd.colors)
    if rise is not None:
        # With the cut below the item, the surface beside it is still there.
        # (Thin parts of other items are never well inside an outline.)
        own = _well_outlined(points, photo_views)
        points, colours = points[own], colours[own]
    _, nearest = cKDTree(points).query(vertices)
    body = np.arange(len(points))
    if floor is not None:
        # Points just above the cut are as likely carpet pile or the item's
        # shadow as the item. They would colour whatever no photo shows near
        # the floor (the foot of a side seen only from above), so a point
        # further up does that instead when one lies about straight above. A
        # part that lies along the floor has none there, and keeps its own.
        height = points @ frame[2] - (floor - level)
        top = floor - level + FLOOR_BAND * float(np.percentile(height, 99.5))
        clear = np.flatnonzero(points @ frame[2] > top)
        if len(clear) >= 100:
            body = clear
            reach, above = cKDTree(points[body]).query(vertices)
            gap = np.clip(top - vertices @ frame[2], 0.0, None)
            swap = reach <= gap + 2 * cell
            nearest[swap] = body[above[swap]]
    vertex_colours = colours[nearest]
    if floor is not None:
        # No photo shows the underside. Give it the colour of the item's lower
        # part.
        height = points[body] @ frame[2]
        low_part = body[height <= np.percentile(height, 25)]
        bottom = floor
        if profile is not None:
            bottom = profile(vertices @ frame[0], vertices @ frame[1])[0]
        below = vertices @ frame[2] < bottom + cell
        vertex_colours[below] = colours[low_part].mean(axis=0)
    colours = vertex_colours
    mesh.vertex_colors = o3d.utility.Vector3dVector(colours)
    return mesh


def _poisson_mesh(pcd, corners, support, level, report):
    """Smooth closed surface fitted to the item's points."""
    import open3d as o3d

    voxel = float(np.linalg.norm(np.ptp(corners, axis=0))) / ITEM_VOXELS
    coarsest = voxel * 3
    sampled = pcd.voxel_down_sample(voxel)
    # Photos that show the item small give fewer points than that grid has
    # cells. Coarsen until neighbouring samples can average out their noise.
    while len(pcd.points) < 3 * len(sampled.points) and voxel < coarsest:
        voxel *= 1.25
        sampled = pcd.voxel_down_sample(voxel)
    report(62)
    pcd = _item_cluster(sampled, voxel)
    log.info("Item has %d points (voxel %.5f)", len(pcd.points), voxel)
    if len(pcd.points) < 500:
        raise ScanError(TOO_LITTLE_OF_ITEM)
    if support is not None:
        pcd = _close_bottom(pcd, support, level, voxel)
    report(65)

    log.info("Estimating normals on %d points...", len(pcd.points))
    towards = np.asarray(pcd.normals).copy() if pcd.has_normals() else None
    pcd.estimate_normals(
        search_param=o3d.geometry.KDTreeSearchParamHybrid(radius=voxel * 3, max_nn=30)
    )
    normals = np.asarray(pcd.normals)
    if towards is None:
        # Point every normal away from the middle of the item. Works for compact
        # items (boxes, shoes, bottles) but not for the inside of a hollow.
        towards = np.asarray(pcd.points) - pcd.get_center()
    flip = (towards * normals).sum(axis=1) < 0
    normals[flip] *= -1
    pcd.normals = o3d.utility.Vector3dVector(normals)
    report(72)

    log.info("Poisson surface reconstruction (depth %d)...", POISSON_DEPTH)
    with stage("poisson"):
        mesh, _densities = o3d.geometry.TriangleMesh.create_from_point_cloud_poisson(
            pcd, depth=POISSON_DEPTH, n_threads=POISSON_THREADS
        )
    report(77)
    # Poisson closes the surface over what no photo showed. Keep that closure:
    # trimming or cropping it away is what used to leave holes. Where it
    # balloons past the item, press it back onto the box around the points.
    seen = np.asarray(pcd.points)
    margin = voxel * 3
    mesh.vertices = o3d.utility.Vector3dVector(
        np.clip(
            np.asarray(mesh.vertices),
            seen.min(axis=0) - margin,
            seen.max(axis=0) + margin,
        )
    )
    clusters, sizes, _ = mesh.cluster_connected_triangles()
    clusters, sizes = np.asarray(clusters), np.asarray(sizes)
    if len(sizes) > 1:
        mesh.remove_triangles_by_mask(clusters != sizes.argmax())
    mesh.remove_degenerate_triangles()
    mesh.remove_unreferenced_vertices()
    return mesh


def _finish_mesh(mesh, support, dense, report, photo_views=None):
    """Simplify the detailed surface into the light model the game loads."""
    import open3d as o3d

    openings = len(_rim_loops(np.asarray(mesh.triangles), len(mesh.vertices)))
    log.info("Surface has %d opening(s) before simplification", openings)

    # Preserve surface colors before smoothing/decimation averages them away.
    if dense is not None:
        dense.update(
            vertices=np.asarray(mesh.vertices).copy(),
            triangles=np.asarray(mesh.triangles).copy(),
            colours=np.asarray(mesh.vertex_colors).copy(),
        )

    if FLATTEN_PASSES > 0:
        with stage("flatten_noise"):
            mesh.vertices = o3d.utility.Vector3dVector(
                _flatten_noise(
                    np.asarray(mesh.vertices),
                    np.asarray(mesh.triangles),
                    FLATTEN_PASSES,
                )
            )
    if SMOOTH_ITERATIONS > 0:
        log.info("Smoothing surfaces (%d passes)...", SMOOTH_ITERATIONS)
        mesh = mesh.filter_smooth_taubin(number_of_iterations=SMOOTH_ITERATIONS)
    report(82)

    if len(mesh.triangles) > TARGET_TRIANGLES:
        log.info(
            "Decimating %d -> %d triangles...", len(mesh.triangles), TARGET_TRIANGLES
        )
        mesh = mesh.simplify_quadric_decimation(
            target_number_of_triangles=TARGET_TRIANGLES
        )
    if len(mesh.triangles) == 0:
        raise RuntimeError("Surface reconstruction produced an empty mesh")

    vertices = np.asarray(mesh.vertices)
    triangles = np.asarray(mesh.triangles)
    vertex_colours = (
        np.asarray(mesh.vertex_colors)
        if mesh.has_vertex_colors()
        else np.full((len(vertices), 3), 0.7)
    )
    vertices, triangles, vertex_colours = _close_holes(
        vertices, triangles, vertex_colours
    )
    vertices = _smooth_vertices(vertices, triangles, SMOOTH_FINAL_ITERATIONS)
    vertices = _unfold_flat_areas(vertices, triangles)
    if dense is not None:
        # Camera poses refer to reconstruction space, before game orientation.
        dense["projection_vertices"] = vertices.copy()
    # Bottom down, resting on y=0, centred in x/z. The first photo's camera
    # goes along, to tell which side is the item's front.
    camera = _first_camera(photo_views) if dense is not None else None
    carried = None
    if dense is not None:
        parts = [dense["vertices"]] + ([camera] if camera is not None else [])
        carried = np.concatenate(parts)
    vertices = _stand_on_bottom(np.asarray(vertices), support, carried, photo_views)
    if dense is not None:
        dense["vertices"] = carried[: len(dense["vertices"])]
    if camera is not None:
        eye, down, forward = carried[-3:]
        # Applied to the written model (build_textured_model): turning the
        # mesh before Blender lays out its texture would change that layout.
        dense["turn"] = front_turn(vertices, eye, down - eye, forward - eye)
        log.info(
            "The first photo shows the item's front; turning it %.0f degrees",
            np.degrees(dense["turn"]),
        )
    report(85)
    return vertices, triangles, vertex_colours


def _first_camera(photo_views) -> np.ndarray | None:
    """The first photo's camera as three points, or None without photos.

    The points are its position and one unit along its picture-down (+y) and
    viewing (+z) axes, so that moving them with the model moves the camera.
    """
    if not photo_views:
        return None
    pose = np.linalg.inv(np.asarray(photo_views[0]["world_to_camera"], np.float64))
    eye = pose[:3, 3]
    return np.stack([eye, eye + pose[:3, 1], eye + pose[:3, 2]])


# --------------------------------------------------------------------------
# Which way the model faces
# --------------------------------------------------------------------------
#
# Models are Y-up glTF resting on y=0, and their front is +z: glTF, Godot and
# the preview renderer all treat +z as the side that faces the viewer. The
# website preview looks at it from the front right and a little above
# (render_preview.py), and a model placed in the game before any turning shows
# +z to the aisle side of its table (game/scripts/store/market.gd).
#
# A new scan's front is the side its first photo shows, since people start
# from the front (the first photo kept: one left out as misplaced cannot say).
# When the item's footprint is about a rectangle, the front is squared to the
# nearest of its sides, so a box faces the shopper flat on rather than corner
# first. The turn is applied to the written GLB, after Blender laid out the
# texture, so it changes nothing else. orient.py turns finished scans by hand.


def _turn_matrix(angle: float) -> np.ndarray:
    """Rotation by `angle` radians about +y, as Godot's Basis(Vector3.UP, angle)."""
    c, s = np.cos(angle), np.sin(angle)
    return np.array([[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]])


def _toward_photographer(centre, eye, down, forward) -> np.ndarray | None:
    """Unit (x, z) direction from the item towards where a photo was taken.

    `eye` is the camera's position, `down` and `forward` its picture-down
    (+y) and viewing (+z) axes, all in the model's Y-up space.
    """
    offset = np.asarray(eye, np.float64) - centre
    flat = offset[[0, 2]]
    if np.linalg.norm(flat) >= FRONT_STEEP * np.linalg.norm(offset) > 0:
        return flat / np.linalg.norm(flat)
    # From nearly straight above. Tilting the phone up from looking down
    # moves its forward axis away from the photographer and its picture-down
    # axis towards them; the difference points to them at any tilt.
    flat = (np.asarray(down, np.float64) - np.asarray(forward, np.float64))[[0, 2]]
    length = float(np.linalg.norm(flat))
    return flat / length if length > 1e-6 else None


def _box_sides(footprint: np.ndarray) -> float | None:
    """Heading of the sides of a box-like footprint, or None if it is not one.

    `footprint` is the item's (x, z) points. A heading is the angle from +z
    towards +x. The result is that of one side of the smallest rectangle
    around the points, in [0, pi/2); the other sides are quarter turns from
    it. None when the points fill less than FRONT_BOX_FILL of the rectangle.
    """
    from scipy.spatial import ConvexHull, QhullError

    try:
        hull = ConvexHull(np.asarray(footprint, np.float64))
    except (QhullError, ValueError):
        return None
    corners = hull.points[hull.vertices]
    edges = np.roll(corners, -1, axis=0) - corners
    # The smallest rectangle has a side along one of the hull's edges.
    best, best_area = None, np.inf
    for angle in np.arctan2(edges[:, 0], edges[:, 1]) % (np.pi / 2):
        along = corners @ np.array([np.sin(angle), np.cos(angle)])
        across = corners @ np.array([np.cos(angle), -np.sin(angle)])
        area = float(np.ptp(along) * np.ptp(across))
        if area < best_area:
            best, best_area = float(angle), area
    if best is None or best_area <= 0 or hull.volume < FRONT_BOX_FILL * best_area:
        return None
    return best


def front_turn(vertices, eye, down, forward) -> float:
    """Turn about +y (radians) that brings the side a photo shows to +z.

    `vertices` is the model standing Y-up; the photo's camera is given as in
    _toward_photographer. A box-like model is squared to its nearest side.
    """
    vertices = np.asarray(vertices, np.float64)
    centre = (vertices.min(axis=0) + vertices.max(axis=0)) / 2
    direction = _toward_photographer(centre, eye, down, forward)
    if direction is None:
        return 0.0
    front = float(np.arctan2(direction[0], direction[1]))
    sides = _box_sides(vertices[:, [0, 2]])
    if sides is not None:
        quarter = np.pi / 2
        front = sides + round((front - sides) / quarter) * quarter
    return float(np.remainder(-front + np.pi, 2 * np.pi) - np.pi)


def square_turn(vertices) -> float:
    """Smallest turn about +y that squares a box-like model to the axes, else 0."""
    sides = _box_sides(np.asarray(vertices, np.float64)[:, [0, 2]])
    if sides is None:
        return 0.0
    return -(sides if sides <= np.pi / 4 else sides - np.pi / 2)


def _glb_vec3(document: dict, binary: bytearray, index: int) -> np.ndarray:
    """Writable view of a float VEC3 accessor's values inside `binary`."""
    accessor = document["accessors"][index]
    view = document["bufferViews"][accessor["bufferView"]]
    if (
        accessor.get("componentType") != 5126  # float
        or accessor.get("type") != "VEC3"
        or "sparse" in accessor
        or view.get("byteStride", 12) != 12
        or view.get("buffer", 0) != 0
    ):
        raise ValueError("Unsupported vertex layout in the model")
    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    count = int(accessor["count"])
    return np.frombuffer(binary, "<f4", count * 3, start).reshape(count, 3)


def _read_glb(path: Path) -> tuple[dict, bytearray]:
    import json
    import struct

    raw = Path(path).read_bytes()
    magic, version, _total = struct.unpack_from("<4sII", raw, 0)
    size, kind = struct.unpack_from("<I4s", raw, 12)
    if magic != b"glTF" or version != 2 or kind != b"JSON":
        raise ValueError(f"{path} is not a binary glTF 2.0 file")
    document = json.loads(raw[20 : 20 + size])
    binary_size, binary_kind = struct.unpack_from("<I4s", raw, 20 + size)
    if binary_kind != b"BIN\0":
        raise ValueError(f"{path} has no binary chunk")
    return document, bytearray(raw[28 + size : 28 + size + binary_size])


def glb_positions(path: Path) -> np.ndarray:
    """Every vertex position of a GLB the worker wrote."""
    document, binary = _read_glb(path)
    return np.concatenate(
        [
            _glb_vec3(document, binary, primitive["attributes"]["POSITION"]).copy()
            for mesh in document["meshes"]
            for primitive in mesh["primitives"]
        ]
    )


def turn_glb(path: Path, rotation) -> None:
    """Turn a GLB's mesh by `rotation`: an angle about +y in radians, or 3x3.

    Afterwards the model rests on y=0 and is centred in x and z, as the
    pipeline leaves it. Only vertex positions and normals change: indices,
    UVs, texture and material stay byte for byte as they were.
    """
    import json
    import struct

    matrix = (
        _turn_matrix(rotation)
        if np.ndim(rotation) == 0
        else np.asarray(rotation, np.float64)
    )
    document, binary = _read_glb(path)
    if any(
        key in node
        for node in document.get("nodes", [])
        for key in ("matrix", "rotation", "translation", "scale")
    ):
        raise ValueError("Models with node transforms are not supported")
    positions, normals = set(), set()
    for mesh in document.get("meshes", []):
        for primitive in mesh["primitives"]:
            attributes = primitive["attributes"]
            if "TANGENT" in attributes or primitive.get("targets"):
                raise ValueError(
                    "Models with tangents or morph targets are not supported"
                )
            positions.add(attributes["POSITION"])
            if "NORMAL" in attributes:
                normals.add(attributes["NORMAL"])
    if not positions:
        raise ValueError(f"{path} has no mesh")

    turned = {
        index: _glb_vec3(document, binary, index).astype(np.float64) @ matrix.T
        for index in positions
    }
    everything = np.concatenate(list(turned.values()))
    low, high = everything.min(axis=0), everything.max(axis=0)
    shift = np.array([(low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2])
    for index, values in turned.items():
        stored = _glb_vec3(document, binary, index)
        stored[:] = values - shift
        document["accessors"][index]["min"] = stored.min(axis=0).tolist()
        document["accessors"][index]["max"] = stored.max(axis=0).tolist()
    for index in normals:
        stored = _glb_vec3(document, binary, index)
        stored[:] = stored.astype(np.float64) @ matrix.T

    text = json.dumps(document, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    temporary = Path(path).with_name(Path(path).name + ".tmp")
    with open(temporary, "wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, 28 + len(text) + len(binary)))
        file.write(struct.pack("<I4s", len(text), b"JSON"))
        file.write(text)
        file.write(struct.pack("<I4s", len(binary), b"BIN\0"))
        file.write(binary)
    os.replace(temporary, path)


# --------------------------------------------------------------------------
# 4. Export
# --------------------------------------------------------------------------


def build_textured_model(
    points,
    colours,
    output,
    work,
    report=_ignore_progress,
    *,
    photo_views=None,
    device="cpu",
    viewpoints=None,
):
    from texture import export_textured_glb

    if photo_views:
        points, colours, photo_views, viewpoints = _drop_misplaced_photos(
            points, colours, photo_views, viewpoints
        )
    dense = {}
    vertices, triangles, _ = build_mesh(
        points,
        colours,
        report,
        dense=dense,
        photo_views=photo_views,
        device=device,
        viewpoints=viewpoints,
    )
    export_textured_glb(
        vertices,
        triangles,
        dense,
        output,
        work,
        report=report,
        photo_views=photo_views,
        device=device,
    )
    if dense.get("turn"):
        turn_glb(output, dense["turn"])


# --------------------------------------------------------------------------
# Entry points
# --------------------------------------------------------------------------


@timed("pipeline")
def run_pipeline(
    image_paths: Sequence[Path],
    output_glb: Path,
    report: ProgressFn = _ignore_progress,
) -> None:
    """Photos in, .glb out. Raises ScanError when its message is fit for users."""
    if not 3 <= len(image_paths) <= 20:
        raise ScanError("A scan requires 3 to 20 photos")
    log_resources()
    log.info(
        "Scan settings: subsample=%d triangles=%d smoothing=%d final_smoothing=%d poisson_depth=%d poisson_threads=%d",
        reconstruction_subsample(),
        TARGET_TRIANGLES,
        SMOOTH_ITERATIONS,
        SMOOTH_FINAL_ITERATIONS,
        POISSON_DEPTH,
        POISSON_THREADS,
    )
    # A folder of this run's own: a re-run of the same scan (or one a killed
    # run left behind) must not share or delete it.
    output_glb.parent.mkdir(parents=True, exist_ok=True)
    work_dir = Path(tempfile.mkdtemp(prefix="work-", dir=output_glb.parent))
    try:
        report(3)
        files = prepare_images(image_paths, work_dir / "images")
        report(8)
        device = get_device()
        photo_views: list = []
        viewpoints: list = []
        points, colours = reconstruct_point_cloud(
            files,
            work_dir / "mast3r-cache",
            device,
            report,
            photo_views=photo_views,
            original_paths=image_paths,
            viewpoints=viewpoints,
        )
        report(60)
        if outline.enabled():
            outline.add_outlines(photo_views, work_dir / "outlines", device)
        build_textured_model(
            points,
            colours,
            output_glb,
            work_dir,
            report,
            photo_views=photo_views,
            device=device,
            viewpoints=viewpoints[0],
        )
        report(95)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


def _synthetic_sphere(count: int = 60_000) -> tuple[np.ndarray, np.ndarray]:
    """A noisy coloured sphere plus stray points, to exercise build_mesh."""
    rng = np.random.default_rng(0)
    directions = rng.normal(size=(count, 3))
    directions /= np.linalg.norm(directions, axis=1, keepdims=True)
    sphere = directions * 0.15 + rng.normal(scale=0.001, size=(count, 3))
    strays = rng.uniform(-1.0, 1.0, size=(500, 3))
    points = np.concatenate([sphere, strays])
    colours = np.clip(points / 0.3 + 0.5, 0.0, 1.0)
    return points, colours


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("images", nargs="*", type=Path, help="photos of one item")
    parser.add_argument("-o", "--output", type=Path, default=Path("model.glb"))
    parser.add_argument(
        "--demo-sphere",
        action="store_true",
        help="skip MASt3R and mesh a synthetic sphere (tests Open3D + GLB export)",
    )
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")

    if args.demo_sphere:
        points, colours = _synthetic_sphere()
        with tempfile.TemporaryDirectory() as tmp:
            build_textured_model(points, colours, args.output, Path(tmp))
    elif args.images:
        run_pipeline(args.images, args.output, report=lambda p: log.info("%d%%", p))
    else:
        parser.error("give some photos, or use --demo-sphere")
    log.info("Wrote %s", args.output)


if __name__ == "__main__":
    main()
