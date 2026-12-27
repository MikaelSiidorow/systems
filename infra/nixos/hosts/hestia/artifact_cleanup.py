"""Prune only ignored, reproducible files. Default to reporting candidates."""

import argparse
import os
import re
import subprocess
import time
from pathlib import Path

DAY = 86400
EXPORT = re.compile(
    r"Stitchback-DEMO(?:-(?:Windows-x64|Linux-x86_64)(?:-Private)?(?:-[0-9a-f]{8,40})?)?"
    r"\.(?:zip|exe|tar\.gz|pck|x86_64)"
)


def busy_paths():
    busy = set()
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if proc.stat().st_uid != os.getuid() or proc.name == str(os.getpid()):
                continue
            for link in [proc / "cwd", proc / "exe", *(proc / "fd").iterdir()]:
                try:
                    path = link.readlink()
                except OSError:
                    continue
                if path.is_absolute():
                    busy.add(path)
                    busy.update(path.parents)
        except (FileNotFoundError, PermissionError):
            continue
    return busy


def candidates(repo, now, busy):
    project = repo / "project.godot"
    stitchback = (
        project.is_file()
        and not project.is_symlink()
        and (
            'config/name="Stitchback"'
            in project.read_text(errors="replace").splitlines()
        )
    )
    caches = []
    if stitchback:
        caches.append(("artifacts/boss-check", "run-*/seed-*.trace"))
    if project.is_file() and not project.is_symlink():
        caches.append((".godot/imported", "*"))
    if (repo / "package.json").is_file():
        caches.append((".next/cache", "*"))
    for base, pattern in caches:
        root = repo / base
        if not root.is_dir() or root in busy or root.resolve() != root:
            continue
        for path in root.rglob(pattern):
            if (
                path.is_file()
                and not path.is_symlink()
                and path.stat().st_mtime < now - 7 * DAY
            ):
                yield path

    if not stitchback:
        return

    # Keep two recent runs for each kind of export. Never remove whole runs:
    # these also contain screenshots, manifests, notes and logs.
    root = repo / "artifacts/demo-check"
    if not root.is_dir() or root.resolve() != root:
        return
    keep = {}
    runs = [p for p in root.iterdir() if p.is_dir() and not p.is_symlink()]
    for run in sorted(runs, key=lambda p: p.stat().st_mtime, reverse=True):
        exports = [
            p
            for p in run.iterdir()
            if EXPORT.fullmatch(p.name) and not p.is_symlink() and p.is_file()
        ]
        formats = {re.sub(r"-[0-9a-f]{8,40}\.", ".", p.name) for p in exports}
        protected = any(keep.get(fmt, 0) < 2 for fmt in formats)
        for fmt in formats:
            keep[fmt] = keep.get(fmt, 0) + 1
        if protected or run in busy or run.stat().st_mtime >= now - 3 * DAY:
            continue
        if any(p.lstat().st_mtime >= now - 3 * DAY for p in run.rglob("*")):
            continue
        yield from exports


def clean(repo, now, busy, apply):
    if repo in busy or repo.resolve() != repo or not (repo / ".git").exists():
        return
    paths = list(candidates(repo, now, busy))
    if not paths:
        return
    # Git omits tracked paths from check-ignore, even under ignored directories.
    result = subprocess.run(
        ["git", "-C", repo, "check-ignore", "-z", "--stdin"],
        input=b"".join(bytes(p.relative_to(repo)) + b"\0" for p in paths),
        stdout=subprocess.PIPE,
        check=False,
    )
    if result.returncode not in (0, 1):
        raise RuntimeError(f"Cannot check ignored paths in {repo}")
    ignored = set(result.stdout.split(b"\0"))
    size = count = 0
    for p in paths:
        if bytes(p.relative_to(repo)) not in ignored or p.resolve() != p:
            continue
        size += p.stat().st_size
        count += 1
        if apply:
            p.unlink()
    print(f"{repo}: {count} files, {size / 2**20:.1f} MiB logical, apply={apply}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    home = Path.home()
    busy = busy_paths()
    for repo in [
        home / "git/graverun",
        home / "git/stitchback-replay",
        *(home / ".t3/worktrees").glob("*/*"),
    ]:
        clean(repo, time.time(), busy, args.apply)
