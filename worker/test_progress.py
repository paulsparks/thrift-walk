"""Progress bridge regressions; no GPU or MASt3R imports required."""

import unittest
from functools import partial
from types import SimpleNamespace

from tqdm import tqdm

from pipeline import _alignment_progress


class AlignmentProgressTests(unittest.TestCase):
    def make_module(self):
        module = SimpleNamespace(tqdm=partial(tqdm, disable=True))

        def matching():
            for _ in module.tqdm(range(30)):
                pass

        def preparation():
            for _ in module.tqdm(range(5)):
                pass

        def optimization():
            for total in (500, 200):
                with module.tqdm(total=total) as bar:
                    for _ in range(total):
                        bar.update(1)

        module.forward_mast3r = matching
        module.prepare_canonical_data = preparation
        module.sparse_scene_optimizer = optimization
        return module

    def test_completed_work_is_monotonic_and_deduplicated(self):
        module = self.make_module()
        originals = vars(module).copy()
        updates = []
        with _alignment_progress(module, updates.append):
            module.forward_mast3r()
            self.assertEqual(updates[-1], 32)
            module.prepare_canonical_data()
            self.assertEqual(updates[-1], 36)
            module.sparse_scene_optimizer()
            self.assertEqual(updates[-1], 58)
        self.assertEqual(updates, sorted(set(updates)))
        self.assertGreater(len(updates), 40)
        self.assertEqual(vars(module), originals)

    def test_failure_does_not_complete_stage_and_restores_hooks(self):
        module = self.make_module()

        def fail():
            for index in module.tqdm(range(30)):
                if index == 2:
                    raise RuntimeError("inference failed")

        module.forward_mast3r = fail
        originals = vars(module).copy()
        updates = []
        with self.assertRaisesRegex(RuntimeError, "inference failed"):
            with _alignment_progress(module, updates.append):
                module.forward_mast3r()
        self.assertLess(max(updates), 32)
        self.assertEqual(vars(module), originals)


if __name__ == "__main__":
    unittest.main()
