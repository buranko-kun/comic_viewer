"""Launch the Debug app on macOS with a generated 20-page comic."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
import zlib


def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data)))


def page(index):
    header = struct.pack(">IIBBBBB", 1600, 2400, 8, 2, 0, 0, 0)
    rows = []
    for y in range(60):
        row = b"".join(bytes(((x * 13 + index) % 256, y * 4, index * 12)) * 40
                       for x in range(40))
        rows.append((b"\0" + row) * 40)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 1)) + chunk(b"IEND", b""))


with tempfile.TemporaryDirectory() as directory:
    archive = Path(directory) / "memory.cbz"
    with zipfile.ZipFile(archive, "w") as book:
        for index in range(20):
            book.writestr(f"{index:03d}.png", page(index))
    for mode in ("model", "visible"):
        env = dict(os.environ, COMIC_VIEWER_MEMORY_MODE=mode, COMIC_VIEWER_BENCHMARK_START=str(time.time()),
                   COMIC_VIEWER_MEMORY_FIXTURE=str(archive))
        run = subprocess.run([sys.argv[1]], env=env, stdout=subprocess.PIPE,
                             text=True, timeout=90, check=True)
        print(run.stdout)
        if "APP_MEMORY_COMPLETE" not in run.stdout:
            raise SystemExit("Incomplete application memory profile")
