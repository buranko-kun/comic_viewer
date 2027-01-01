#!/usr/bin/env python3
"""Report local build storage. Only --clean-caches can remove generated caches."""
import argparse
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
CACHES = {"CompilationCache.noindex", "Index.noindex", "ModuleCache.noindex",
          "SDKStatCaches.noindex"}


def generated_caches(build):
    if build.is_symlink() or not build.is_dir():
        return
    for parent in [build, *sorted(build.iterdir())]:
        if parent.is_symlink() or not (parent / "info.plist").is_file():
            continue
        for name in sorted(CACHES):
            path = parent / name
            if path.is_dir() and not path.is_symlink():
                yield path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clean-caches", action="store_true",
                        help="Remove only Xcode caches in build/. Close Xcode first.")
    args = parser.parse_args()
    for folder in [BUILD, ROOT / ".local-backups"]:
        if folder.is_dir():
            subprocess.run(["du", "-sh", str(folder)], check=True)
    paths = list(generated_caches(BUILD))
    if not paths:
        print("No eligible Xcode caches.")
        return
    if args.clean_caches:
        for name in ["Xcode", "xcodebuild", "XCBBuildService"]:
            if subprocess.run(["pgrep", "-x", name], stdout=subprocess.DEVNULL).returncode != 1:
                parser.error("Cannot confirm Xcode is idle. Close it and retry.")
    for path in paths:
        subprocess.run(["du", "-sh", str(path)], check=True)
        if args.clean_caches:
            relative = str(path.relative_to(ROOT))
            if subprocess.check_output(["git", "ls-files", "--", relative], cwd=ROOT):
                parser.error(f"Tracked files in {relative}")
            shutil.rmtree(path)


if __name__ == "__main__":
    main()
