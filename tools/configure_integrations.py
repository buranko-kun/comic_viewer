#!/usr/bin/env python3
"""Generate the macOS project with explicitly selected optional integrations."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--notion", action="store_true", help="Include the Notion reading tracker")
    parser.add_argument("--torrents", action="store_true", help="Include BitTorrent transfers and seeding")
    args = parser.parse_args()
    if not args.notion and not args.torrents:
        subprocess.run(["xcodegen", "generate"], cwd=ROOT, check=True)
        return

    flags, sources, tests = [], [], []
    app = {"sources": sources}
    spec = {"include": ["project.yml"], "targets": {
        "ComicViewer": app, "ComicViewerTests": {"sources": tests}
    }}
    if args.notion:
        flags.append("-DENABLE_NOTION")
        sources.append({"path": "Sources/Integrations/Notion"})
        tests.append({"path": "Tests/NotionTrackerTests.swift"})
    if args.torrents:
        flags.append("-DENABLE_TORRENTS")
        sources.append({"path": "Sources/Integrations/Torrents"})
        tests.extend({"path": "Tests/" + name} for name in
                     ["TorrentCreatorTests.swift", "TorrentMetadataSeedingTests.swift"])
        spec["packages"] = {"SwiftTorrent": {
            "url": "https://github.com/warppipe/swift-torrent.git",
            "revision": "79ab342c50621d69bce0d6f61228fcaf70c4ae48"
        }}
        app["dependencies"] = [{"package": "SwiftTorrent", "product": "SwiftTorrent"}]

    for target in spec["targets"].values():
        target["settings"] = {"base": {"OTHER_SWIFT_FLAGS": "$(inherited) " + " ".join(flags)}}
    with tempfile.NamedTemporaryFile(mode="w", dir=ROOT, suffix=".json") as overlay:
        json.dump(spec, overlay)
        overlay.flush()
        subprocess.run(["xcodegen", "generate", "--spec", overlay.name], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
