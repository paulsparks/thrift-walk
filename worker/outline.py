"""The item's outline in each photo.

A segmentation model (BiRefNet) marks which pixels of a photo show the item
and which show what it stands on or in front of. The pipeline uses these
outlines to tell the item's points from the rest of the scene (OUTLINED in
pipeline.py) and to shape the model: what photos show as background is empty,
and what they show as item is not carved away (the OUTLINE_ settings in
volume.py). That is what makes clear glass and items among other things come
out whole.

BiRefNet is a git clone (worker/birefnet), like MASt3R, and runs in a process
of its own (outline_model.py). Its code is a set of top-level modules
(`models`, `config`, `utils`, `dataset`), names that MASt3R's CroCo uses too,
so the two cannot be imported side by side. The process ends when the photos
are done, which also hands its GPU memory back.

Outlines are an aid, not a requirement: when the model is not installed or
fails, the scan carries on without them, as it does with `SCAN_OUTLINES=0`.
"""

from __future__ import annotations

import logging
import os
import subprocess
import sys
from pathlib import Path

import numpy as np

from diagnostics import timed

log = logging.getLogger("pipeline")

WORKER_DIR = Path(__file__).resolve().parent
OUTLINE_DIR = WORKER_DIR / "birefnet"
MODEL_NAME = "ZhengPeng7/BiRefNet"
# The weights the outlines were tested with. Keep in step with
# OUTLINE_MODEL_REVISION in Dockerfile.runpod.
MODEL_REVISION = "e2bf8e4460fc8fa32bba5ea4d94b3233d367b0e4"
MODEL_FILE = "model.safetensors"
# BiRefNet was trained on square pictures of this size.
INPUT_SIDE = 1024
# The model's picture is cut from the photo at this many times MASt3R's
# resolution, so it sees more detail than MASt3R did.
DETAIL = 3
# An outline holding less or more of the picture than this is no outline of
# an item (nothing found, or everything), and that photo goes without one.
MIN_SHARE = 0.002
MAX_SHARE = 0.9
# With outlines in fewer photos than this, none are used.
MIN_PHOTOS = 3
# Seconds allowed for loading the model and outlining every photo. It takes 9 to
# 23 s on a GPU, and a whole scan is stopped after 300 s: a model that hangs has
# to be given up on early enough to finish the scan without it.
TIMEOUT = 90


def enabled() -> bool:
    return os.environ.get("SCAN_OUTLINES", "1") != "0"


def _weights() -> Path:
    """The weights file: SCAN_OUTLINE_MODEL_PATH (a file, or a folder holding
    model.safetensors), or else a download that is kept for later scans."""
    setting = os.environ.get("SCAN_OUTLINE_MODEL_PATH")
    if setting:
        path = Path(setting)
        return path / MODEL_FILE if path.is_dir() else path
    from huggingface_hub import hf_hub_download

    return Path(hf_hub_download(MODEL_NAME, MODEL_FILE, revision=MODEL_REVISION))


def model_input(view) -> np.ndarray:
    """The part of the photo MASt3R saw, as the model's square RGB picture."""
    from PIL import Image

    from photo_texture import _upright_photo

    height, width = view["depth"].shape
    resized_width, resized_height = view["resized_size"]
    left, top = view["crop_offset"]
    photo = Image.fromarray(_upright_photo(view["path"]))
    photo = photo.resize(
        (resized_width * DETAIL, resized_height * DETAIL), Image.LANCZOS
    ).crop(
        (
            left * DETAIL,
            top * DETAIL,
            (left + width) * DETAIL,
            (top + height) * DETAIL,
        )
    )
    return np.asarray(photo.resize((INPUT_SIDE, INPUT_SIDE), Image.BILINEAR)).copy()


def to_mask(outline: np.ndarray, shape: tuple[int, int]) -> np.ndarray:
    """The model's square outline on a photo's depth map grid (rows, columns):
    per pixel, the share of it that shows the item."""
    from PIL import Image

    rows, columns = shape
    picture = Image.fromarray(np.asarray(outline, dtype=np.float32), mode="F")
    mask = np.asarray(picture.resize((columns, rows), Image.BOX), dtype=np.float32)
    return np.clip(mask, 0.0, 1.0)


def usable(mask: np.ndarray) -> bool:
    return MIN_SHARE <= float((mask >= 0.5).mean()) <= MAX_SHARE


def run_model(pictures: np.ndarray, work: Path, device: str) -> np.ndarray:
    """BiRefNet's outline (0..1) for each N x S x S x 3 picture, in its own
    process. Raises when BiRefNet is not installed or fails."""
    if not (OUTLINE_DIR / "models" / "birefnet.py").is_file():
        raise RuntimeError(
            "BiRefNet is not installed. From the repo root run: "
            "git submodule update --init worker/birefnet"
        )
    work.mkdir(parents=True, exist_ok=True)
    source, result = work / "pictures.npy", work / "outlines.npy"
    np.save(source, pictures)
    subprocess.run(
        [
            sys.executable,
            str(WORKER_DIR / "outline_model.py"),
            str(OUTLINE_DIR),
            str(_weights()),
            device,
            str(source),
            str(result),
        ],
        check=True,
        timeout=TIMEOUT,
    )
    outlines = np.load(result)
    if outlines.shape != pictures.shape[:3]:
        raise ValueError("BiRefNet returned outlines of the wrong size")
    return outlines.astype(np.float32)


@timed("outlines", cuda=True)
def add_outlines(photo_views, work: Path, device: str, run=run_model) -> int:
    """Give each photo's record its outline of the item: "mask", on the
    depth map's grid, 1 inside. Returns how many photos got one.

    A photo whose outline cannot be one (see MIN_SHARE) goes without. On any
    failure no photo gets one and the scan carries on.
    """
    if not photo_views:
        return 0
    torch = sys.modules.get("torch")
    if device == "cuda" and torch is not None:
        # MASt3R is done for now; let the other process have the memory
        # PyTorch is holding on to.
        torch.cuda.empty_cache()
    try:
        pictures = np.stack([model_input(view) for view in photo_views])
        outlines = run(pictures, work, device)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        log.warning("No outlines of the item (%s); carrying on without them", error)
        return 0
    masks = [
        to_mask(outline, view["depth"].shape)
        for outline, view in zip(outlines, photo_views, strict=True)
    ]
    good = [usable(mask) for mask in masks]
    if sum(good) < MIN_PHOTOS:
        log.warning(
            "The item could be outlined in only %d of %d photos; "
            "carrying on without outlines",
            sum(good),
            len(masks),
        )
        return 0
    for view, mask, keep in zip(photo_views, masks, good, strict=True):
        if keep:
            view["mask"] = mask
    log.info(
        "Outlined the item in %d of %d photos (%.0f%% of a photo on average)",
        sum(good),
        len(masks),
        100
        * np.mean(
            [
                (mask >= 0.5).mean()
                for mask, keep in zip(masks, good, strict=True)
                if keep
            ]
        ),
    )
    return sum(good)
