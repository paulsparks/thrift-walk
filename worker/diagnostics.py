"""Stage timings for worker logs, including subprocess CPU time, and the error
whose message is meant for the player."""

import json
import logging
import os
import resource
import sys
import time
from contextlib import contextmanager
from functools import wraps
from pathlib import Path

log = logging.getLogger("pipeline")


class ScanError(RuntimeError, ValueError):
    """A scan failed for a reason the player can act on.

    The website shows the message as it is, so it must be written for the player
    and never quote a path, a URL or another exception. Every other error is
    shown as a general message (see run_worker.process and
    runpod_handler.handler), and its details stay in the log.
    """


def log_resources():
    details = {"logical_cpus": os.cpu_count()}
    if hasattr(os, "sched_getaffinity"):
        details["affinity_cpus"] = len(os.sched_getaffinity(0))
    # cgroup v2 quota: e.g. '200000 100000' means two CPU cores.
    try:
        quota, period = Path("/sys/fs/cgroup/cpu.max").read_text().split()
        details["cpu_quota_cores"] = (
            None if quota == "max" else int(quota) / int(period)
        )
    except (OSError, ValueError):
        pass
    log.info("scan_resources %s", json.dumps(details))


def _cpu_seconds():
    usages = [
        resource.getrusage(who)
        for who in (resource.RUSAGE_SELF, resource.RUSAGE_CHILDREN)
    ]
    return sum(item.ru_utime + item.ru_stime for item in usages)


@contextmanager
def stage(name, *, cuda=False):
    # Do not import torch for CPU-only scripts. Synchronize only at GPU stage
    # boundaries so queued kernels are charged to the stage that launched them.
    torch = sys.modules.get("torch") if cuda else None
    gpu = torch is not None and torch.cuda.is_available()
    if gpu:
        torch.cuda.synchronize()
    started, cpu_started = time.perf_counter(), _cpu_seconds()
    outcome = "error"
    try:
        yield
        if gpu:
            torch.cuda.synchronize()
        outcome = "ok"
    finally:
        details = {
            "stage": name,
            "wall_seconds": round(time.perf_counter() - started, 3),
            "cpu_seconds": round(_cpu_seconds() - cpu_started, 3),
            "outcome": outcome,
        }
        log.info("scan_timing %s", json.dumps(details))


def timed(name, *, cuda=False):
    def decorate(function):
        @wraps(function)
        def wrapped(*args, **kwargs):
            with stage(name, cuda=cuda):
                return function(*args, **kwargs)

        return wrapped

    return decorate
