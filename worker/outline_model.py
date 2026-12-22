"""Run BiRefNet over prepared pictures, in a process of its own (see outline.py).

    python outline_model.py <BiRefNet clone> <weights.safetensors> <device> \\
        <pictures.npy> <outlines.npy>

<pictures.npy> holds N x S x S x 3 RGB bytes; <outlines.npy> receives N x S x S
values from 0 (background) to 1 (the item). Without the last two arguments the
model is only loaded, which checks an installation.

Keep this file free of imports from the rest of the worker: BiRefNet's clone
goes first on sys.path, and its module names are common ones.
"""

import sys

import numpy as np
import torch
from safetensors.torch import load_file

# What BiRefNet's training pictures were normalised with (ImageNet).
MEAN = (0.485, 0.456, 0.406)
STD = (0.229, 0.224, 0.225)


def load_model(code: str, weights: str, device: str):
    sys.path.insert(0, code)
    from models.birefnet import BiRefNet

    # The file holds every weight, the backbone's included: nothing else is
    # downloaded.
    model = BiRefNet(bb_pretrained=False)
    missing, _ = model.load_state_dict(load_file(weights), strict=False)
    if missing:
        raise RuntimeError(
            f"{weights} lacks {len(missing)} of the model's weights "
            f"(the first is {missing[0]}): it does not belong to this BiRefNet"
        )
    return model.to(device).eval()


def outline(model, pictures: np.ndarray, device: str) -> np.ndarray:
    mean = torch.tensor(MEAN, device=device).view(1, 3, 1, 1)
    std = torch.tensor(STD, device=device).view(1, 3, 1, 1)
    outlines = np.empty(pictures.shape[:3], dtype=np.float16)
    with torch.no_grad():
        # One picture at a time: memory use stays the same however many
        # photos a scan has.
        for index, picture in enumerate(pictures):
            x = torch.from_numpy(picture).to(device).permute(2, 0, 1)[None]
            x = (x.float() / 255 - mean) / std
            # The model returns its outline at several scales; the last is
            # the full-size one.
            outlines[index] = model(x)[-1].sigmoid()[0, 0].float().cpu().numpy()
    return outlines


def main(argv: list[str]) -> None:
    if len(argv) not in (3, 5):
        raise SystemExit(__doc__)
    code, weights, device = argv[:3]
    model = load_model(code, weights, device)
    if len(argv) == 5:
        np.save(argv[4], outline(model, np.load(argv[3]), device))


if __name__ == "__main__":
    main(sys.argv[1:])
