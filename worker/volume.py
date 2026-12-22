"""Surface from the cameras' depth maps: keep what no photo saw through.

Every photo comes with a depth map. Along each of its pixels the space in
front of the depth it measured is empty, a thin shell around that depth is
surface, and whatever lies behind is unknown. That evidence is gathered from
all photos on a grid of cells. Cells that photos saw through are outside,
cells near measured surfaces take the averaged signed distance to them, and
cells no photo could see into count as solid. The zero level of the grid is
then a closed surface: measured where a photo saw it, and a plain cap where
none did (the underside, the inside).

Compared with fitting a smooth surface to the merged points, this uses what
the cameras saw *through*. Gaps between thin parts stay open, the space under
an item on legs is cleared, and stray points hanging off silhouettes are cut
away by the photos that look past them.
"""

from __future__ import annotations

import logging

import numpy as np

from diagnostics import timed

log = logging.getLogger("pipeline")

# Photos never agree exactly on where a surface is. Measurements within this
# many cells of each other are averaged into one surface; further apart they
# count as different surfaces. Thin parts come out about this thick.
TRUNCATION_CELLS = 3.0
# A pixel this much further away (relative to depth) than a neighbour lies
# behind a silhouette. Depth there is smeared between the two surfaces, so
# such pixels only vouch for the empty space in front of the nearer one.
EDGE_STEP = 0.03
MIN_CONFIDENCE = 1.5
# Softens the grid before the surface is read off it, in cells.
SMOOTHING_CELLS = 0.7
# A pixel MASt3R dropped counts as measured again unless it lies more than
# this many cells in front of what another photo measured. Photos of a plain
# item differ by a cell or two all over; a stray point is much further out.
RESTORE_CELLS = 6.0
# ... or within this many pixels of a silhouette. Thin parts (spokes, rims)
# are all silhouette, and every extra measurement that is slightly off wears
# them thinner.
RESTORE_EDGE_PIXELS = 4
# A photo may come with the item's outline ("mask", 1 inside). A spot that
# this many photos show as background is empty, and no place for a measured
# surface. One photo alone can have a part of the item missing from its
# outline.
OUTLINE_MISSES = 2
# The model must cover the item's outline in every photo. Where carving left
# it short of one, the photos saw through the item (clear glass does this:
# they measure its far side, or what stands behind it), and the cells along
# those lines of sight are solid again as far as the outlines allow. Pixels
# this far inside an outline are the ones that must be covered.
OUTLINE_MARGIN = 3
# Parts of the carved model thinner than about twice this many cells do not
# count as covering an outline: smoothing and simplifying remove them.
OUTLINE_THIN = 1
# Only parts of the outlines' common volume at least twice this many cells
# thick are made solid again: thin parts (spokes, rims) stay as carved.
OUTLINE_CORE = 3
# ... and only where the photos whose outlines hold a cell look at it from
# well apart. Seen from one side only, outlines say nothing about how far
# back the item goes. This is the length of those photos' mean direction: 1
# when they all look the same way, 0 when they look from all round.
OUTLINE_AROUND = 0.8
# Thin parts (spokes, rims, a strap) are made solid again on stronger grounds:
# at least this many photos, and this share of those that outline the cell,
# must show the item right there where the carved model shows them nothing.
# Slack in the outlines does not pass for a part this way: it lies in front of
# or behind the model in most photos, so they do not find it missing.
THIN_VOTES = 3
THIN_SHARE = 0.4
# A thin part is at least this many cells. The tissue box collects some 30 on
# the rim of its opening, which made a stray tab; the cannon's wheels are 6400.
THIN_CELLS = 100
# When the photos saw through this much of the item (the share of the
# outlines' common volume made solid again above), its measured depths are
# mostly its far side or what stands behind it, and every one of them leaves
# a dent: the item is shaped from the outlines alone wherever they hold it
# from all round. Clear glass bottles 0.16 to 0.29; an opaque radio 0.10
# (shaped from its outlines, its labels smear), the cannon 0.04, the oil
# bottle and tissue box none.
SEE_THROUGH = 0.13
# ... but within this many cells of the outlines' surface, the measured
# surface still counts: what was measured that close is the item's own
# surface (a label on the glass), and the photos' colours belong on it.
SEE_THROUGH_SKIN = 3.0
# A photo that sees through more than this share of what the other photos
# measured (or 2.5 times the typical share) is badly placed or looked at thin
# parts edge on. Its say on what is empty counts for less.
DOUBT_LIMIT = 0.06
DOUBTED_WEIGHT = 0.5
# A spot fewer photos than this outline is no part of the item, when at least
# OUTLINED_PHOTOS of them come with an outline: a scrap of floor at the border
# of the scan, which one photo's outline took in and no other photo shows.
OUTLINE_LEAST = 2
OUTLINED_PHOTOS = 4
# How far past the item's measured points (their convex hull) the space no
# photo saw into still counts as solid, in cells.
UNSEEN_MARGIN = 3.0
SAMPLES_PER_PHOTO = 20_000
CHUNK = 1 << 21


def _prepare(view, tensor, restored=None):
    """Depth maps and camera of one photo, as tensors.

    `restored` marks dropped pixels that count as measured after all.
    """
    import torch

    def nearest_of(usable):
        return _nearest(depth, usable)

    depth = tensor(view["depth"])[None, None]
    confidence = tensor(view["confidence"])[None, None]
    valid = torch.isfinite(depth) & (depth > 0)
    known = valid & (confidence > MIN_CONFIDENCE)
    nearest = nearest_of(known)
    # MASt3R zeroes the confidence of a pixel whose point lies in front of
    # what a surer photo measured, by any margin. Such a pixel is no surface,
    # but the photo did see about that far.
    reach = nearest_of(known | (valid & (confidence == 0)))
    # Restored pixels say where the surface is. What the photo saw through
    # still goes by the pixels MASt3R kept: thin parts are easily carved away.
    surface = known if restored is None else known | (valid & restored[None, None])
    depth = torch.where(surface, depth, torch.zeros_like(depth))
    # The near side of a silhouette is a real surface, however thin the part.
    edge = (depth > nearest_of(surface) * (1 + EDGE_STEP)).float()
    return {
        "depth": depth,
        "known": known,
        "measured": surface.float(),
        "nearest": nearest,
        "reach": reach,
        "edge": edge,
        **({"mask": tensor(view["mask"])[None, None]} if "mask" in view else {}),
        **_camera(view, tensor),
    }


def _nearest(depth, usable):
    """Per pixel, the nearest usable depth among it and its eight neighbours.

    0 where none is usable. Both maps are 1x1xHxW.
    """
    import torch
    import torch.nn.functional as F

    # Unusable pixels must not look like a near surface to their neighbours.
    far = torch.where(usable, depth, torch.full_like(depth, float("inf")))
    near = -F.max_pool2d(-far, 3, stride=1, padding=1)
    return torch.where(torch.isfinite(near), near, torch.zeros_like(far))


def _camera(view, tensor):
    pose = tensor(view["world_to_camera"])
    return {
        "K": tensor(view["K"]),
        "rotation": pose[:3, :3],
        "translation": pose[:3, 3],
    }


def _unproject(depth, camera):
    """World point of every pixel of a depth map (HxW), row by row."""
    import torch

    height, width = depth.shape
    ys, xs = torch.meshgrid(
        torch.arange(height, device=depth.device, dtype=torch.float32),
        torch.arange(width, device=depth.device, dtype=torch.float32),
        indexing="ij",
    )
    rays = torch.stack([xs, ys, torch.ones_like(xs)], dim=-1).reshape(-1, 3)
    points = (rays @ torch.linalg.inv(camera["K"]).T) * depth.reshape(-1, 1)
    return (points - camera["translation"]) @ camera["rotation"]


def restore_dropped(views, cell, tensor, up=None, floor=None) -> list:
    """Per photo, the dropped pixels that were sound measurements (HxW masks).

    MASt3R drops a pixel for lying in front of what a surer photo measured, by
    any margin at all. On a plain or shiny item the photos' depths differ by a
    cell or so everywhere, and a third of its surface is dropped that way,
    leaving too few measurements to average into a smooth face: it comes out
    lumpy. So a dropped pixel counts again unless it lies clearly in front of
    something another photo measured, as a stray point does, or sits beside a
    silhouette. Photos without a record of what MASt3R made of them before
    dropping get None.

    With `up` (unit vector) and `floor` (height along it), pixels as close to
    the floor as a stray point may be to a surface stay dropped too: photos
    disagree on the floor's height more than on anything, and those would
    come back as scraps of floor around the item's foot.
    """
    import torch
    import torch.nn.functional as F

    cameras, depths, nearest, dropped = [], [], [], []
    for view in views:
        depth = tensor(view["depth"])
        valid = torch.isfinite(depth) & (depth > 0)
        before = view.get("raw_confidence")
        if before is None:
            return [None] * len(views)
        trusted = valid & (tensor(before) > MIN_CONFIDENCE)
        cameras.append(_camera(view, tensor))
        depths.append(torch.where(trusted, depth, torch.zeros_like(depth)))
        nearest.append(_nearest(depth[None, None], trusted[None, None]))
        # A silhouette is a step in depth, or the border of what the photo
        # has a usable depth for.
        span = 2 * RESTORE_EDGE_PIXELS + 1
        usable = depths[-1][None, None]
        far = F.max_pool2d(usable, 3, stride=1, padding=1)
        near = -F.max_pool2d(-usable, 3, stride=1, padding=1)  # 0 at a border
        edge = (far > near * (1 + EDGE_STEP)).float()
        edge = F.max_pool2d(edge, span, stride=1, padding=span // 2)[0, 0] > 0
        dropped.append(trusted & (tensor(view["confidence"]) == 0) & ~edge)

    restored = []
    for i, candidates in enumerate(dropped):
        index = torch.nonzero(candidates.reshape(-1))[:, 0]
        points = _unproject(depths[i], cameras[i])[index]
        sound = torch.ones(len(index), dtype=torch.bool, device=index.device)
        if floor is not None:
            sound &= points @ up > floor + RESTORE_CELLS * cell
        for j, camera in enumerate(cameras):
            if j == i or not len(index):
                continue
            z, inside, grid = _project(points, {"depth": depths[j], **camera}, tensor)
            # In front of everything that photo measured around there. A
            # photo seeing the surface edge on looks past it a pixel further.
            other = _lookup(nearest[j], grid)
            sound &= ~(inside & (other > 0) & (z < other - RESTORE_CELLS * cell))
        mask = torch.zeros_like(candidates).reshape(-1)
        mask[index[sound]] = True
        restored.append(mask.reshape(candidates.shape))
    log.info(
        "Dropped pixels counted as measured after all: %d of %d",
        sum(int(mask.sum()) for mask in restored),
        sum(int(mask.sum()) for mask in dropped),
    )
    return restored


def seen_through(views, tensor) -> list:
    """Per photo, the pixels inside the item's outline whose depth is not the
    item's: the point they measured is background in other photos' outlines.

    Glass does this (the photo sees what is behind it), and so do reflections
    and outlines drawn a little too wide. None for a photo without an outline,
    and for all of them when too few have one to outvote a wrong outline.
    """
    import torch

    outlined = [i for i, view in enumerate(views) if "mask" in view]
    flagged: list = [None] * len(views)
    if len(outlined) <= OUTLINE_MISSES:
        return flagged
    cameras = {i: _camera(views[i], tensor) for i in outlined}
    masks = {i: tensor(views[i]["mask"])[None, None] for i in outlined}
    for i in outlined:
        depth = tensor(views[i]["depth"])
        valid = torch.isfinite(depth) & (depth > 0)
        points = _unproject(
            torch.where(valid, depth, torch.ones_like(depth)), cameras[i]
        )
        misses = torch.zeros(len(points), device=points.device)
        for j in outlined:
            if j == i:
                continue
            _, inside, grid = _project(
                points, {**cameras[j], "depth": masks[j]}, tensor
            )
            misses += (inside & (_lookup(masks[j], grid, "bilinear") < 0.5)).float()
        own = masks[i][0, 0] >= 0.5
        flagged[i] = valid & own & (misses >= OUTLINE_MISSES).reshape(depth.shape)
    return flagged


def _project(world, view, tensor):
    """Depth of each point in this photo, whether it is in frame, and where."""
    height, width = view["depth"].shape[-2:]
    camera = world @ view["rotation"].T + view["translation"]
    z = camera[:, 2]
    uv = (camera @ view["K"].T)[:, :2] / z.clamp_min(1e-8)[:, None]
    inside = (
        (z > 0)
        & (uv[:, 0] >= 0)
        & (uv[:, 0] <= width - 1)
        & (uv[:, 1] >= 0)
        & (uv[:, 1] <= height - 1)
    )
    grid = ((uv + 0.5) * tensor([2 / width, 2 / height]) - 1)[None, None]
    return z, inside, grid


def _lookup(image, grid, mode="nearest"):
    import torch.nn.functional as F

    return F.grid_sample(
        image, grid, mode=mode, padding_mode="zeros", align_corners=False
    )[0, 0, 0]


def _measured(view, to_grid, low, high, floor, margin):
    """World points this photo measured cleanly inside the box."""
    world = _unproject(view["depth"][0, 0], view)
    local = world @ to_grid.T
    keep = view["known"].reshape(-1) & (view["edge"].reshape(-1) == 0)
    keep &= ((local >= low) & (local <= high)).all(dim=1)
    if floor is not None:
        keep &= local[:, 2] > floor + margin
    world = world[keep]
    return world[:: max(1, len(world) // SAMPLES_PER_PHOTO)]


def photo_weights(prepared, measured, truncation, tensor) -> list[float]:
    """How much each photo's view of empty space counts.

    A photo is doubted when it sees through much of what the others measured.
    """
    import torch

    doubt = torch.zeros(len(prepared))
    for j, view in enumerate(prepared):
        rates = []
        for i, points in enumerate(measured):
            if i == j or len(points) < 100:
                continue
            z, inside, grid = _project(points, view, tensor)
            near = _lookup(view["nearest"], grid)
            through = inside & (near > 0) & (z < near - truncation)
            rates.append(through.float().mean())
        if rates:
            doubt[j] = torch.stack(rates).mean()
    limit = max(DOUBT_LIMIT, 2.5 * float(doubt.median()))
    weights = [1.0 if value <= limit else DOUBTED_WEIGHT for value in doubt.tolist()]
    doubted = [index + 1 for index, weight in enumerate(weights) if weight < 1]
    log.info(
        "Share of the other photos' surfaces each photo sees through: %s; "
        "doubted photos: %s",
        " ".join(f"{value:.3f}" for value in doubt.tolist()),
        doubted or "none",
    )
    return weights


def _smooth(field, sigma):
    """Gaussian blur of a 3D grid."""
    import torch
    import torch.nn.functional as F

    radius = int(np.ceil(3 * sigma))
    kernel = torch.exp(
        -0.5 * (torch.arange(-radius, radius + 1, device=field.device) / sigma) ** 2
    )
    kernel = kernel / kernel.sum()
    field = field[None, None]
    for axis in range(3):
        shape = [1, 1, 1, 1, 1]
        shape[2 + axis] = -1
        padding = [0, 0, 0, 0, 0, 0]
        padding[2 * (2 - axis)] = padding[2 * (2 - axis) + 1] = radius
        field = F.conv3d(F.pad(field, padding, mode="replicate"), kernel.view(shape))
    return field[0, 0]


def _cells(start, stop, shape, device):
    """Numbers of the cells start..stop and their (i, j, k) positions."""
    import torch

    index = torch.arange(start, stop, device=device)
    ijk = torch.stack(
        [
            index // (shape[1] * shape[2]),
            (index // shape[2]) % shape[1],
            index % shape[2],
        ],
        dim=1,
    )
    return index, ijk


def _beyond_hull(points, base, shape, cell, margin, tensor):
    """Cells more than `margin` outside the convex hull of `points`."""
    import torch
    from scipy.spatial import ConvexHull

    planes = tensor(ConvexHull(points).equations)
    planes = torch.unique((planes * 1e4).round(), dim=0) / 1e4
    count = int(np.prod(shape))
    beyond = torch.zeros(count, dtype=torch.bool, device=base.device)
    step = max(1, CHUNK * 8 // len(planes))
    for start in range(0, count, step):
        index, ijk = _cells(start, min(start + step, count), shape, base.device)
        at = base + ijk * cell
        beyond[index] = (at @ planes[:, :3].T + planes[:, 3]).amax(dim=1) > margin
    return beyond


def _cover_outlines(
    outside,
    misses,
    within,
    towards,
    prepared,
    base,
    shape,
    cell,
    to_grid,
    floor,
    tensor,
):
    """`outside` with the cells solid again that the outlines need.

    A pixel well inside a photo's outline looks at the item, so its line of
    sight must meet the model somewhere. Where carving emptied all of it, the
    cells on it that lie deep in the outlines' common volume are solid again,
    and with them the cells between those and that volume's surface. Thin parts
    have no such depth, and come back where several photos miss the same spot.
    """
    import torch
    import torch.nn.functional as F

    def pooled(cells, radius, sign):
        """Grown (sign 1) or shrunk (sign -1) by `radius` cells."""
        grid = sign * cells.float().reshape(1, 1, *shape)
        grid = F.max_pool3d(grid, 2 * radius + 1, stride=1, padding=radius)
        return (sign * grid > 0.5).reshape(-1)

    count = outside.numel()
    device = outside.device
    above = torch.ones(count, dtype=torch.bool, device=device)
    if floor is not None:
        layer = torch.arange(count, device=device) % shape[2]
        above = base[2] + layer * cell >= floor
    solid = ~outside & above
    if OUTLINE_THIN > 0:
        solid = pooled(solid, int(OUTLINE_THIN), -1)
    needed = torch.zeros(count, dtype=torch.bool, device=device)
    missed = torch.zeros(count, device=device)  # photos that miss a part here
    bare_pixels = outline_pixels = 0
    for view in prepared:
        if "mask" not in view:
            continue
        height, width = view["mask"].shape[-2:]
        scale = tensor([width / 2, height / 2])
        cover = torch.zeros(height * width, device=device)
        apart = 1.0
        for start in range(0, count, CHUNK):
            index, ijk = _cells(start, min(start + CHUNK, count), shape, device)
            z, inside, grid = _project((base + ijk * cell) @ to_grid, view, tensor)
            keep = inside & solid[index]
            if not keep.any():
                continue
            pixel = ((grid[0, 0, keep] + 1) * scale - 0.5).round().long()
            cover[
                pixel[:, 1].clamp(0, height - 1) * width
                + pixel[:, 0].clamp(0, width - 1)
            ] = 1
            apart = max(apart, float((view["K"][0, 0] * cell / z[keep]).median()))
        # Neighbouring cells land `apart` pixels from each other on the photo.
        reach = int(np.ceil(apart))
        cover = F.max_pool2d(
            cover.reshape(1, 1, height, width), 2 * reach + 1, stride=1, padding=reach
        )
        margin = int(OUTLINE_MARGIN) + reach
        core = -F.max_pool2d(
            -(view["mask"] >= 0.5).float(), 2 * margin + 1, stride=1, padding=margin
        )
        bare = ((core > 0.5) & (cover < 0.5)).float()
        # The same without the margin, which no thin part is wide enough for.
        slim = ((view["mask"] >= 0.5) & (cover < 0.5)).float()
        bare_pixels += int(bare.sum())
        outline_pixels += int((core > 0.5).sum())
        if not slim.any():
            continue
        for start in range(0, count, CHUNK):
            index, ijk = _cells(start, min(start + CHUNK, count), shape, device)
            _, inside, grid = _project((base + ijk * cell) @ to_grid, view, tensor)
            needed[index] |= inside & (_lookup(bare, grid) > 0.5)
            missed[index] += (inside & (_lookup(slim, grid) > 0.5)).float()
    hull = (misses < OUTLINE_MISSES) & (within >= 2) & above
    radius = int(OUTLINE_CORE)
    deep = pooled(hull, radius, -1) if radius > 0 else hull
    around = towards.norm(dim=1) <= OUTLINE_AROUND * within
    needed &= outside & deep & around
    share = 100 * int(needed.sum()) / max(int(deep.sum()), 1)
    if radius > 0:
        needed = pooled(needed, radius, 1) & hull & outside
    thin = (
        outside
        & hull
        & around
        & (missed >= THIN_VOTES)
        & (missed >= THIN_SHARE * within)
        & ~needed
    )
    if thin.any():
        from scipy import ndimage

        parts, _ = ndimage.label(
            thin.reshape(shape).cpu().numpy(), structure=np.ones((3, 3, 3), bool)
        )
        large = np.bincount(parts.ravel()) >= THIN_CELLS
        large[0] = False  # not a part
        thin = torch.as_tensor(large[parts].reshape(-1), device=device)
    log.info(
        "Outline pixels the carved model left bare: %.1f%%; "
        "of the outlines' volume made solid again: %.1f%%, and %d cells of thin parts",
        100 * bare_pixels / max(outline_pixels, 1),
        share,
        int(thin.sum()),
    )
    return outside & ~needed & ~thin


@timed("carve_surface", cuda=True)
def carve_field(
    views,
    frame: np.ndarray,
    low: np.ndarray,
    high: np.ndarray,
    cell: float,
    device: str = "cpu",
    floor: float | None = None,
    profile=None,
    extent: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray]:
    """Signed distance grid for the box `low`..`high`, in units of truncation.

    `frame` (3x3) has the grid's axes as rows, so a world point p sits at
    `frame @ p` in grid coordinates; `low` and `high` are in those coordinates.
    With `floor`, everything below that height on the last axis is outside.
    `profile(x, y)` is for an item that lies flat, with `floor` below all of
    it: that height per column, and the height above which only a measured
    surface is part of the item. Its outlines tell such an item from the floor.
    `extent` (Nx3, grid coordinates) are the item's measured points. With no
    floor to end it, the space behind the item that no photo saw into goes on
    to the end of the grid; with `extent` it ends at those points' hull.
    Returns (field, origin): field[i, j, k] belongs to the cell centred at
    `origin + (i, j, k) * cell`. Positive is outside; the outermost cells
    always are, so the zero level is closed.
    """
    import torch
    import torch.nn.functional as F

    def tensor(value):
        return torch.as_tensor(
            np.asarray(value, dtype=np.float32), dtype=torch.float32, device=device
        )

    pad = 2
    origin = np.asarray(low, dtype=np.float64) - pad * cell
    shape = [
        int(n)
        for n in np.ceil((np.asarray(high) - origin) / cell).astype(int) + pad + 1
    ]
    count = int(np.prod(shape))
    truncation = TRUNCATION_CELLS * cell
    to_grid = tensor(frame)  # rows are the grid's axes

    through = seen_through(views, tensor)
    if any(flag is not None for flag in through):
        # Such a pixel measured nothing of the item and saw through nothing:
        # between MASt3R's "dropped" (0) and "sure", for both confidences.
        unsure = np.float32(MIN_CONFIDENCE / 2)
        cleaned = []
        for view, flag in zip(views, through, strict=True):
            if flag is not None:
                flag = flag.cpu().numpy()
                view = {
                    **view,
                    "confidence": np.where(flag, unsure, view["confidence"]),
                }
                if "raw_confidence" in view:
                    view["raw_confidence"] = np.where(
                        flag, unsure, view["raw_confidence"]
                    )
            cleaned.append(view)
        views = cleaned
        log.info(
            "Pixels inside the item's outline that measured the background: %d",
            sum(int(flag.sum()) for flag in through if flag is not None),
        )
    prepared = [
        _prepare(view, tensor, restored)
        for view, restored in zip(
            views,
            restore_dropped(
                views,
                cell,
                tensor,
                to_grid[2],
                floor if profile is None else None,
            ),
            strict=True,
        )
    ]
    measured = [
        _measured(view, to_grid, tensor(low), tensor(high), floor, truncation)
        for view in prepared
    ]
    weights = photo_weights(prepared, measured, truncation, tensor)

    total = torch.zeros(count, device=device)  # signed distances near surfaces
    shells = torch.zeros(count, device=device)  # photos that measured one nearby
    votes = torch.zeros(count, device=device)  # photos that saw through the cell
    hints = torch.zeros(count, device=device)  # ... judging by dropped pixels
    outlines = any("mask" in view for view in prepared)
    if outlines:
        misses = torch.zeros(count, device=device)  # photos showing background
        within = torch.zeros(count, device=device)  # photos outlining the cell
        clear = torch.zeros(count, dtype=torch.bool, device=device)  # a sure miss
        towards = torch.zeros(count, 3, device=device)  # ... their directions
    base = tensor(origin)
    for view, weight in zip(prepared, weights, strict=True):
        for start in range(0, count, CHUNK):
            index, ijk = _cells(start, min(start + CHUNK, count), shape, device)
            world = (base + ijk * cell) @ to_grid
            z, inside, grid = _project(world, view, tensor)
            near = _lookup(view["nearest"], grid)
            smooth = _lookup(view["depth"], grid, "bilinear")
            # In front of everything nearby: empty, whatever the pixel is.
            empty = inside & (near > 0) & (z < near - truncation)
            # Close to a cleanly measured surface: the signed distance to it.
            # Depth between pixels is a blend, which means nothing where one
            # of the four pixels has none: blending with those put scraps of
            # surface in mid-air beside silhouettes.
            signed = (smooth - z) / truncation
            shell = (
                inside
                & ~empty
                & (_lookup(view["edge"], grid) == 0)
                & (_lookup(view["measured"], grid, "bilinear") > 0.999)
                & (signed > -1)
            )
            if "mask" in view:
                # Outside the item's outline is background, whatever the
                # photo measured there.
                outlined = inside & (_lookup(view["mask"], grid, "bilinear") >= 0.5)
                shell &= outlined
                misses[index] += (inside & ~outlined).float()
                if weight == 1:
                    clear[index] |= inside & ~outlined
                within[index] += outlined.float()
                ray = world + view["translation"] @ view["rotation"]
                towards[index] += F.normalize(ray, dim=1) * outlined[:, None]
            # Past pixels MASt3R dropped: a weaker sign of empty space.
            reach = _lookup(view["reach"], grid)
            hint = inside & ~empty & (reach > 0) & (z < reach - truncation)
            votes[index] += weight * empty.float()
            hints[index] += weight * hint.float()
            total[index] += signed.clamp(-1, 1) * shell.float()
            shells[index] += shell.float()
    # Where photos measured a surface, it takes at least as many to say the
    # spot is empty; where none did, one photo seeing through is enough, even
    # one going by pixels MASt3R dropped. Without those, a bit of space that
    # only such pixels look through stays behind as a strand beside the item.
    outside = ((votes >= 2) & (votes >= shells)) | (
        (votes + hints >= 1) & (shells == 0)
    )
    above_face = None
    if profile is not None:
        x, y = (origin[axis] + np.arange(shape[axis]) * cell for axis in (0, 1))
        bottom, top = profile(*np.meshgrid(x, y, indexing="ij"))
        layers = origin[2] + torch.arange(shape[2], device=device) * cell
        above_face = (layers > tensor(top)[..., None]).reshape(-1) & (shells == 0)
        outside |= above_face
    if extent is not None:
        outside |= (shells == 0) & _beyond_hull(
            extent, base, shape, cell, UNSEEN_MARGIN * cell, tensor
        )
    if outlines:
        outside |= misses >= OUTLINE_MISSES
        if sum("mask" in view for view in prepared) >= OUTLINED_PHOTOS:
            outside |= within < OUTLINE_LEAST
        if profile is not None:
            # A flat item is seen whole by every photo that has it in frame,
            # so what one (well placed) shows as background, and none measured,
            # is not hidden part of the item but the space behind a raised part.
            outside |= clear & (shells == 0)
        carved = outside
        outside = _cover_outlines(
            outside,
            misses,
            within,
            towards,
            prepared,
            base,
            shape,
            cell,
            to_grid,
            floor,
            tensor,
        )
        if above_face is not None:
            outside |= above_face
        hull = (misses < OUTLINE_MISSES) & (within >= 2)
        restored = float((carved & ~outside & hull).sum()) / max(float(hull.sum()), 1)
        # (Not a flat item: seen only from above, its outlines say nothing
        # about its height.)
        if restored >= SEE_THROUGH and profile is None:
            # Only where the photos look from well apart: elsewhere the
            # outlines leave wedges no photo shows the far end of.
            around = towards.norm(dim=1) <= OUTLINE_AROUND * within
            solid = hull & around
            if SEE_THROUGH_SKIN > 0:
                # Opaque parts (a paper label) are measured just inside the
                # outlines' surface: keep what the photos measured there.
                from scipy import ndimage

                inside = ndimage.distance_transform_edt(
                    np.pad(hull.reshape(shape).cpu().numpy(), 1)
                )[1:-1, 1:-1, 1:-1]
                solid &= torch.as_tensor(
                    inside.reshape(-1) > SEE_THROUGH_SKIN, device=solid.device
                )
            log.info(
                "The photos see through the item (%.0f%% of its outlines' "
                "volume); shaping %.0f%% of it from the outlines alone",
                100 * restored,
                100 * float(solid.sum()) / max(float(hull.sum()), 1),
            )
            outside = outside & ~solid
            shells = torch.where(solid, torch.zeros_like(shells), shells)
    field = torch.where(
        outside,
        torch.ones_like(total),
        torch.where(shells > 0, total / shells.clamp_min(1), -torch.ones_like(total)),
    ).reshape(shape)
    # A stray vote or two drills pinholes into flat faces. Growing the solid
    # by a cell and shrinking it again closes them and changes little else.
    grown = -F.max_pool3d(-field[None, None], 3, stride=1, padding=1)
    field = F.max_pool3d(grown, 3, stride=1, padding=1)[0, 0]
    if SMOOTHING_CELLS > 0:
        field = _smooth(field, SMOOTHING_CELLS)
    if floor is not None:
        layers = origin[2] + torch.arange(shape[2], device=device) * cell
        ends = tensor(floor if profile is None else bottom[..., None])
        below = (ends - layers) / truncation  # positive under the floor
        field = torch.maximum(field, below.clamp(-1, 1))
    field[[0, -1], :, :] = 1
    field[:, [0, -1], :] = 1
    field[:, :, [0, -1]] = 1
    return field.cpu().numpy(), origin


def extract_surface(
    field: np.ndarray, origin: np.ndarray, cell: float, frame: np.ndarray
) -> tuple[np.ndarray, np.ndarray]:
    """Triangles of the zero level, in world coordinates, facing outwards."""
    import open3d as o3d

    mesh = o3d.t.geometry.TriangleMesh.create_isosurfaces(
        o3d.core.Tensor(np.ascontiguousarray(field, dtype=np.float32)), [0.0]
    )
    if len(mesh.vertex.positions) == 0:
        return np.empty((0, 3)), np.empty((0, 3), dtype=np.int64)
    # Open3D indexes the volume (depth, height, width) and reports x along the
    # last axis.
    vertices = mesh.vertex.positions.numpy().astype(np.float64)[:, ::-1]
    triangles = mesh.triangle.indices.numpy().astype(np.int64)
    world = (origin + vertices * cell) @ frame
    corners = world[triangles]
    volume = np.einsum(
        "ij,ij->i", corners[:, 0], np.cross(corners[:, 1], corners[:, 2])
    ).sum()
    if volume < 0:
        triangles = triangles[:, ::-1]
    return world, triangles
