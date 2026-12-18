"""Turn finished scans' models about their up axis, and render their previews again.

A new scan faces the way its first photo saw it (pipeline.front_turn). Scans
finished before that have no camera poses left to learn their front from, so
they keep the turn MASt3R happened to give them. This turns them by hand. Run
it from worker/ while the worker is idle, on the storage folder of each scan:

    python orient.py --turn 90 /path/to/storage/scans/<id> ...

--turn is in degrees about the up axis, counterclockwise seen from above (the
way TURN R turns a model in the game). The preview shows the front and the
right-hand side, so --turn -90 brings the side seen on the right of the
preview to the front, --turn 90 the side hidden on the left, and --turn 180
the back. --square first squares a box-like model to its nearest side. Each model.glb
is turned in place (only its vertex positions and normals change) and its
preview.png rendered again. The originals are kept next to them as
model.before-turn.glb and preview.before-turn.png, the first time only. To
undo, copy those back.
"""

from __future__ import annotations

import argparse
import logging
import math
import os
import shutil
from pathlib import Path

from pipeline import glb_positions, square_turn, turn_glb

log = logging.getLogger("orient")


def _keep_original(path: Path) -> None:
    kept = path.with_name(f"{path.stem}.before-turn{path.suffix}")
    if path.exists() and not kept.exists():
        # Copied under another name first: a copy cut short must not pass
        # for the original the next time, when the model is already turned.
        partial = kept.with_name(kept.name + ".tmp")
        shutil.copy2(path, partial)
        os.replace(partial, kept)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("scans", nargs="+", type=Path, help="scan folders")
    parser.add_argument(
        "--turn",
        type=float,
        default=0.0,
        help="degrees about the up axis, counterclockwise seen from above",
    )
    parser.add_argument(
        "--square",
        action="store_true",
        help="first square a box-like model to its nearest side",
    )
    parser.add_argument(
        "--no-preview", action="store_true", help="leave preview.png as it is"
    )
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    for folder in args.scans:
        if not (folder / "model.glb").is_file():
            parser.error(f"{folder / 'model.glb'} does not exist")
    for folder in args.scans:
        model = folder / "model.glb"
        angle = math.radians(args.turn)
        if args.square:
            angle += square_turn(glb_positions(model))
        if abs(math.remainder(angle, 2 * math.pi)) < 1e-9:
            log.info("%s: left as it was", folder)
            continue
        _keep_original(model)
        turn_glb(model, angle)
        log.info("%s: turned %.1f degrees", folder, math.degrees(angle))
        if not args.no_preview:
            from preview import generate_preview

            _keep_original(folder / "preview.png")
            generate_preview(model)


if __name__ == "__main__":
    main()
