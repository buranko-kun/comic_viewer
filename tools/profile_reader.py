#!/usr/bin/env python3
"""Exercise the opt-in macOS reader diagnostic with deterministic local pages."""
import argparse
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import time
import zipfile
import zlib


def chunk(kind, payload):
    return (struct.pack(">I", len(payload)) + kind + payload +
            struct.pack(">I", zlib.crc32(kind + payload)))


def fixture(path):
    header = struct.pack(">IIBBBBB", 1600, 2400, 8, 2, 0, 0, 0)
    with zipfile.ZipFile(path, "w") as archive:
        for i in range(20):
            rows = (b"\0" + bytes([20 + i, 120, 80]) * 1600) * 2400
            page = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) +
                    chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
            archive.writestr(f"{i:03}.png", page)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="ComicViewer.app built with DEBUG diagnostics")
    args = parser.parse_args()
    binary = args.app.resolve() / "Contents/MacOS/ComicViewer"
    candidates = [binary, binary.with_name("ComicViewer.debug.dylib")]
    if not any(b"COMIC_VIEWER_MEMORY_FIXTURE" in file.read_bytes()
               for file in candidates if file.is_file()):
        parser.error("Build with DEBUG diagnostics first.")
    with tempfile.TemporaryDirectory(prefix="reader-profile-") as directory:
        home = Path(directory)
        (home / "Library").mkdir()
        book = home / "fixture.cbz"
        fixture(book)
        env = dict(os.environ, HOME=directory, CFFIXED_USER_HOME=directory,
                   COMIC_VIEWER_MEMORY_FIXTURE=str(book),
                   COMIC_VIEWER_BENCHMARK_START=str(time.time()))
        run = subprocess.run([str(binary), "-ApplePersistenceIgnoreState", "YES"],
                             env=env, stdout=subprocess.PIPE, text=True, timeout=180)
        for line in run.stdout.splitlines():
            if line.startswith("APP_"):
                print(line)
        if run.returncode or "APP_MEMORY_COMPLETE" not in run.stdout:
            raise SystemExit("Reader diagnostic did not complete.")


if __name__ == "__main__":
    main()
