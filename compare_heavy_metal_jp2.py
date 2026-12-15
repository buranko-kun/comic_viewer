import json
import re
import urllib.request
from pathlib import Path

PLUGIN = Path("plugins/archiveorg-comics/heavy-metal-ia-stream-1.5.6.js")
IDENTIFIER = "heavy-metal-1977-07-01-x-04-july"

source = PLUGIN.read_text(encoding="utf-8")

block_match = re.search(
    r"const\s+JP2_SOURCES\s*=\s*\{(.*?)^\s*\};",
    source,
    re.S | re.M,
)
if not block_match:
    raise SystemExit("Could not find JP2_SOURCES")

mapped = set()
for match in re.finditer(
    r'^\s*"((?:\\.|[^"\\])*)"\s*:\s*\{[^\n]*?\bcount:\s*\d+\s*\},?',
    block_match.group(1),
    re.M,
):
    mapped.add(match.group(1))

url = f"https://archive.org/metadata/{IDENTIFIER}"
request = urllib.request.Request(
    url, headers={"User-Agent": "ComicViewer-JP2-Inventory/1.0"}
)
with urllib.request.urlopen(request, timeout=60) as response:
    metadata = json.load(response)

originals = {}
derivatives = set()

for item in metadata.get("files", []):
    name = item.get("name", "")
    fmt = item.get("format", "")

    if fmt == "Comic Book RAR" and name.lower().endswith(
        (".cbr", ".cbz", ".cb7", ".cbt")
    ):
        originals[name.rsplit(".", 1)[0]] = name

    elif fmt == "Single Page Processed JP2 ZIP" and name.endswith("_jp2.zip"):
        derivatives.add(name[:-len("_jp2.zip")])

candidates = sorted(originals.keys() & derivatives)
candidates = [
    path for path in candidates
    if not path.lower().startswith("metal-hurlant in spanish/")
]

already = [path for path in candidates if path in mapped]
missing = [path for path in candidates if path not in mapped]

print(f"Existing plugin mappings: {len(mapped)}")
print(f"Matching JP2 candidates (excluding Spanish collection): {len(candidates)}")
print(f"Already mapped: {len(already)}")
print(f"NEW CANDIDATES: {len(missing)}")
print("\n".join(missing))
