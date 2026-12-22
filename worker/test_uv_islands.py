import unittest

import numpy as np

from uv_islands import GRID, _covered, split_overlaps


def _strip(count, width=0.05):
    """A strip of `count` squares: vertices along it, and two faces each."""
    faces = []
    for i in range(count):
        a, b, c, d = 2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 3
        faces += [(a, b, c), (b, d, c)]
    return np.array(faces), width


def _most_on_one_spot(uv, faces):
    spots = np.concatenate([_covered(uv[face] * GRID, GRID) for face in faces])
    return np.bincount(spots).max()


class SplitOverlapsTests(unittest.TestCase):
    def layout(self, along):
        """The strip laid out with its rungs at these places."""
        faces, width = _strip(len(along) - 1)
        places = np.array([(x, y) for x in along for y in (0.4, 0.4 + width)])
        return places[faces], faces

    def test_a_flat_island_stays_whole(self):
        uv, faces = self.layout(np.linspace(0.1, 0.9, 9))
        self.assertFalse(split_overlaps(uv, faces, [range(len(faces))]).any())

    def test_a_folded_island_comes_apart(self):
        # Out and back over itself.
        uv, faces = self.layout([0.1, 0.2, 0.3, 0.4, 0.5, 0.42, 0.32, 0.22])
        self.assertEqual(_most_on_one_spot(uv, range(len(faces))), 2)
        pieces = split_overlaps(uv, faces, [range(len(faces))])
        self.assertEqual(sorted(set(pieces)), [0, 1])
        for piece in (0, 1):
            self.assertEqual(_most_on_one_spot(uv, np.flatnonzero(pieces == piece)), 1)

    def test_pieces_of_several_islands_are_kept_apart(self):
        uv, faces = self.layout([0.1, 0.2, 0.3, 0.2, 0.1])
        many = len(faces)
        both = np.concatenate([uv, uv + [0.4, 0.2]])
        islands = [range(many), range(many, 2 * many)]
        pieces = split_overlaps(
            both, np.concatenate([faces, faces + faces.max() + 1]), islands
        )
        moved = [set(pieces[list(island)]) - {0} for island in islands]
        self.assertTrue(moved[0] and moved[1])
        self.assertFalse(moved[0] & moved[1])


if __name__ == "__main__":
    unittest.main()
