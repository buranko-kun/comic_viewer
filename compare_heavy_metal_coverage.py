import json
import re
import urllib.request
from pathlib import Path

PLUGIN = Path("plugins/archiveorg-comics/heavy-metal-ia-stream-1.5.6.js")
IDENTIFIER = "heavy-metal-1977-07-01-x-04-july"

source = PLUGIN.read_text(encoding="utf-8")

def extract_keys(pattern, value):
    match = re.search(pattern, value, re.S | re.M)
    if not match:
        raise SystemExit(f"Could not find table: {pattern}")

    # JS string keys, including escaped punctuation such as \_
    return {
        re.sub(r"\\(.)", r"\1", key)
        for key in re.findall(r'^\s*"((?:\\.|[^"\\])*)"\s*:', match.group(1), re.M)
    }

page_counts = extract_keys(
    r"const\s+PAGE_COUNTS\s*=\s*\{(.*?)^\s*\};", source
)

jp2_sources = extract_keys(
    r"const\s+JP2_SOURCES\s*=\s*\{(.*?)^\s*\};", source
)

url = f"https://archive.org/metadata/{IDENTIFIER}"
request = urllib.request.Request(
    url, headers={"User-Agent": "ComicViewer-Coverage-Check/1.0"}
)

with urllib.request.urlopen(request, timeout=60) as response:
    metadata = json.load(response)

originals = set()
derivatives = set()

for item in metadata.get("files", []):
    name = item.get("name", "")
    fmt = item.get("format", "")

    if fmt == "Comic Book RAR" and name.lower().endswith(
        (".cbr", ".cbz", ".cb7", ".cbt")
    ):
        originals.add(name.rsplit(".", 1)[0])

    elif fmt == "Single Page Processed JP2 ZIP" and name.endswith("_jp2.zip"):
        derivatives.add(name[:-len("_jp2.zip")])

candidates = sorted(originals & derivatives)
candidates = [
    path for path in candidates
    if not path.lower().startswith("metal-hurlant in spanish/")
]

legacy = [p for p in candidates if p in page_counts]
jp2 = [p for p in candidates if p in jp2_sources]
both = [p for p in candidates if p in page_counts and p in jp2_sources]
neither = [p for p in candidates if p not in page_counts and p not in jp2_sources]

print(f"PAGE_COUNTS entries: {len(page_counts)}")
print(f"JP2_SOURCES entries: {len(jp2_sources)}")
print(f"Archive.org candidates: {len(candidates)}")
print()
print(f"Covered by PAGE_COUNTS: {len(legacy)}")
print(f"Covered by JP2_SOURCES: {len(jp2)}")
print(f"Covered by both:        {len(both)}")
print(f"Covered by either:      {len(candidates) - len(neither)}")
print(f"NOT COVERED BY EITHER:  {len(neither)}")

print("\n=== NOT COVERED BY EITHER TABLE ===")
for path in neither:
    print(path)

print("\n=== LEGACY-ONLY (PAGE_COUNTS) ===")
for path in legacy:
    if path not in jp2_sources:
        print(path)
