"""Splits UV islands that lie on top of themselves; used by unwrap_texture.py.

Flattening a curved or folded piece of surface onto a plane can lay one part
of it over another. Both parts then share the same spots of the texture, and
whichever is painted last shows on both: the cannon's brass barrel got a dark
patch from its carriage that way. Runs under Blender's Python: numpy only.
"""

import heapq

import numpy as np

# Overlaps are looked for on a grid this fine, about the final texture's.
GRID = 1024


def _covered(corners: np.ndarray, size: int) -> np.ndarray:
    """Numbers of the grid spots whose centre lies inside a triangle (3x2)."""
    low = np.clip(np.floor(corners.min(axis=0)), 0, size).astype(int)
    high = np.clip(np.ceil(corners.max(axis=0)), 0, size).astype(int)
    if (high <= low).any():
        return np.empty(0, dtype=np.int64)
    x = np.arange(low[0], high[0])
    y = np.arange(low[1], high[1])
    at_x, at_y = x[None, :] + 0.5, y[:, None] + 0.5
    (ax, ay), (bx, by), (cx, cy) = corners
    area = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
    if abs(area) < 1e-9:
        return np.empty(0, dtype=np.int64)
    first = ((by - cy) * (at_x - cx) + (cx - bx) * (at_y - cy)) / area
    second = ((cy - ay) * (at_x - cx) + (ax - cx) * (at_y - cy)) / area
    # Not the very border, which neighbours share.
    inside = (first > 1e-6) & (second > 1e-6) & (first + second < 1 - 1e-6)
    rows, columns = np.nonzero(inside)
    return y[rows].astype(np.int64) * size + x[columns]


def _neighbours(uv: np.ndarray, triangles: np.ndarray) -> list[list[int]]:
    """Per face, the faces it shares an edge with in the layout as well."""
    by_edge: dict = {}
    keys = np.round(uv * 1e6).astype(np.int64)
    for face, (corners, at) in enumerate(
        zip(triangles.tolist(), keys.tolist(), strict=True)
    ):
        ends = [(vertex, *place) for vertex, place in zip(corners, at, strict=True)]
        for i in range(3):
            edge = tuple(sorted((ends[i], ends[(i + 1) % 3])))
            by_edge.setdefault(edge, []).append(face)
    beside: list[list[int]] = [[] for _ in triangles]
    for faces in by_edge.values():
        for face in faces:
            beside[face].extend(other for other in faces if other != face)
    return beside


def split_overlaps(uv: np.ndarray, triangles: np.ndarray, islands) -> np.ndarray:
    """Number of the piece each face belongs to: no piece overlaps itself.

    `uv` (Fx3x2) is the layout in 0..1, `triangles` (Fx3) the vertex numbers
    and `islands` the faces of each island. Faces keep piece 0 where nothing
    overlaps. A piece is grown face by face from its largest one, so it stays
    connected; what would land on it waits for a later piece.
    """
    pieces = np.zeros(len(uv), dtype=np.int64)
    used = 0
    beside = None
    sides = uv[:, 1:] - uv[:, :1]
    areas = np.abs(sides[:, 0, 0] * sides[:, 1, 1] - sides[:, 0, 1] * sides[:, 1, 0])
    for island in islands:
        spots = {face: _covered(uv[face] * GRID, GRID) for face in map(int, island)}
        every = np.concatenate(list(spots.values()))
        if len(np.unique(every)) == len(every):
            continue
        if beside is None:
            beside = _neighbours(uv, triangles)
        waiting = set(spots)
        first = True
        while waiting:
            start = max(waiting, key=lambda face: (areas[face], -face))
            if not first:
                used += 1
            taken: set = set()
            queue, queued = [(-areas[start], start)], {start}
            while queue:
                _, face = heapq.heappop(queue)
                mine = spots[face].tolist()
                if not taken.isdisjoint(mine):
                    continue
                taken.update(mine)
                waiting.discard(face)
                pieces[face] = 0 if first else used
                for other in beside[face]:
                    if other in waiting and other not in queued:
                        queued.add(other)
                        heapq.heappush(queue, (-areas[other], other))
            first = False
    return pieces
