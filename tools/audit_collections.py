#!/usr/bin/env python3
"""Read-only structural audit of local collection JSON, source actions, and file links.

Does not contact websites, download comics, change collections, or infer replacement files.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
from urllib.parse import unquote, urlparse


def audit(base):
    plugins = {p['id']: p for p in json.loads((base / 'source-plugins.json').read_text())} if (base / 'source-plugins.json').exists() else {}
    counts, issues, inventory = Counter(), [], []
    for file in sorted((base / 'collections').glob('*.json')):
        try:
            collection = json.loads(file.read_text())
        except (ValueError, OSError) as error:
            issues.append({'file': file.name, 'problem': 'unreadable collection', 'detail': str(error)})
            continue
        counts['collections'] += 1
        seen = set()
        for item in collection.get('items', []):
            counts['items'] += 1
            kind = item.get('kind', 'online')
            counts[kind] += 1
            row = {'collection': collection.get('name'), 'title': item.get('title'), 'id': item.get('id'), 'kind': kind}
            problems = []
            if item.get('id') in seen:
                problems.append('duplicate item ID')
            seen.add(item.get('id'))
            if kind == 'library':
                path = item.get('path')
                row['path'] = path
                if not path or not Path(path).exists():
                    problems.append('missing local file')
            else:
                remote = item.get('remoteComic') or {}
                page = remote.get('pageString') or item.get('page') or ''
                row['page'] = page
                parsed = urlparse(page)
                if parsed.scheme not in ('http', 'https') or not parsed.hostname:
                    problems.append('invalid source URL')
                owner = remote.get('sourceID')
                identifier = item.get('id', '')
                if not owner and identifier.startswith('plugin:') and '#' in identifier:
                    owner = identifier[7:].split('#', 1)[0]
                if not owner:
                    matches = [p['id'] for p in plugins.values() if 'read' in p.get('capabilities', []) and urlparse(p.get('homepage') or '').hostname == parsed.hostname]
                    if len(matches) == 1:
                        owner = matches[0]
                    elif len(matches) > 1:
                        problems.append('ambiguous readable source')
                row['plugin'] = owner
                if owner:
                    counts['plugin_items'] += 1
                    if owner not in plugins:
                        problems.append('source plugin not installed')
                    elif not plugins[owner].get('enabled'):
                        problems.append('source plugin disabled')
                    if not remote:
                        problems.append('legacy plugin card without saved action')
                    elif 'canRead' not in remote or 'opensCatalog' not in remote:
                        problems.append('incomplete saved source action')
                else:
                    counts['website_or_download_items'] += 1
            cover = item.get('cover') or ''
            if urlparse(cover).scheme == 'file' and not Path(unquote(urlparse(cover).path)).exists():
                problems.append('missing local cover image')
            inventory.append(row)
            for problem in problems:
                issues.append({**row, 'problem': problem})
        if collection.get('readingOrder') is not None:
            counts['reading_lists'] += 1
        for entry in collection.get('readingOrder') or []:
            counts['reading_list_entries'] += 1
            path = entry.get('comicPath')
            if not path:
                counts['unlinked_reading_list_entries'] += 1
            elif not Path(path).exists():
                issues.append({'collection': collection.get('name'), 'title': entry.get('title'), 'path': path, 'problem': 'missing reading-list file'})
            else:
                counts['linked_reading_list_entries'] += 1
    return {'scope': 'Stored actions, URL structure, duplicate IDs, local file/cover existence, and reading-list file links. Website availability and chapter boundaries are not tested.', 'counts': dict(counts), 'issues': issues, 'inventory': inventory}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', type=Path, default=Path.home() / 'Library/Application Support/ComicViewer')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    result = audit(args.base)
    if args.output:
        args.output.write_text(json.dumps(result, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps({'counts': result['counts'], 'issues': result['issues']}, indent=2, ensure_ascii=False))


if __name__ == '__main__':
    main()
