"""Stage the current build's Bazel disk cache for GitHub Actions."""

import os
import stat
import sys
from pathlib import Path


# Count uncompressed bytes and allow for tar headers and padding. Leave room
# below the GitHub quota even for data that compresses poorly.
BUDGET = 9_000_000_000
ENTRY_OVERHEAD = 4096


def stage_cache(source: Path, destination: Path, marker: Path, budget: int = BUDGET) -> None:
    # Bazel 9.2 refreshes mtime on both AC and CAS hits. Round down for file
    # systems and archive tools with second-resolution timestamps.
    start = int(marker.stat().st_mtime)
    entries = []
    stale = 0
    for root, _, files in os.walk(source, followlinks=False):
        folder = Path(root)
        if folder.parent.name not in ("ac", "cas"):
            continue
        for name in files:
            path = folder / name
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode):
                continue
            if info.st_mtime < start:
                stale += 1
                continue
            entries.append((info.st_size, path.relative_to(source)))

    # Preserve the many small compiler results first. If a large output is
    # omitted, Bazel treats the referencing action as a miss and rebuilds it.
    destination.mkdir()
    used = 0
    kept = 0
    stores = set()
    for size, relative in sorted(entries):
        cost = size + ENTRY_OVERHEAD
        if used + cost > budget:
            break
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        os.link(source / relative, target)
        used += cost
        kept += 1
        stores.add(relative.parent.parent.name)

    print(f"Bazel snapshot: {kept} files, {used:,} of {budget:,} budgeted bytes, "
          f"{stale} unused, {len(entries) - kept} over budget.")
    if stores != {"ac", "cas"}:
        raise RuntimeError("No usable Bazel action/content cache pair. Skipping upload.")


if __name__ == "__main__":
    source, destination, marker = map(Path, sys.argv[1:])
    stage_cache(source, destination, marker)
