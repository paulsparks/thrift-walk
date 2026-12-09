"""Run a headless Blender script as a subprocess."""

import os
import subprocess
from pathlib import Path


def run_blender(script: str, *args: Path, timeout: float) -> None:
    """Run worker/<script> in Blender with the given paths after `--`.

    Raises CalledProcessError if the script fails, TimeoutExpired on timeout.
    """
    subprocess.run(
        [
            os.environ.get("BLENDER_BIN", "blender"),
            "--background",
            "-noaudio",
            "--factory-startup",
            "--python-exit-code",
            "1",
            "--python",
            str(Path(__file__).with_name(script)),
            "--",
            *(str(arg.resolve()) for arg in args),
        ],
        check=True,
        timeout=timeout,
    )
