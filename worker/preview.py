"""Generate the UI preview after reconstruction and before publishing a scan."""

from pathlib import Path

from PIL import Image

from blender import run_blender
from diagnostics import timed


@timed("preview")
def generate_preview(model: Path) -> Path:
    destination = model.with_name("preview.png")
    run_blender("render_preview.py", model, destination, timeout=180)
    with Image.open(destination) as image:
        if image.size != (800, 800) or image.mode != "RGBA":
            raise ValueError("Preview must be an 800x800 RGBA PNG")
    return destination
