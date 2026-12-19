#!/usr/bin/env node
// A repeatable source inventory. Text matches are review leads, not a semantic dependency graph.
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const cwd = fileURLToPath(new URL('../', import.meta.url))
const tracked = execFileSync('git', ['ls-files', '-z', '--', 'Sources', 'iOS', 'Shared'], { cwd, encoding: 'utf8' })
const stores = ['AppModel', 'AppRouter', 'CatalogAggregator', 'CatalogSourceStore', 'CollectionStore',
  'DownloadManager', 'LibraryModel', 'OfflineComicStore', 'SourcePluginStore']
const counts = Object.fromEntries(stores.map(name => [name, 0]))
const files = tracked.split('\0').filter(path => path.endsWith('.swift')).map(path => {
  const text = readFileSync(new URL('../' + path, import.meta.url), 'utf8')
  const target = path.split('/')[0]
  if (target === 'Sources') {
    for (const [, name] of text.matchAll(/\b(\w+)\.shared\b/g)) {
      if (Object.hasOwn(counts, name)) counts[name]++
    }
  }
  return { path, target, lines: text.replace(/\n$/, '').split('\n').length,
    detached: [...text.matchAll(/\bTask\.detached\b/g)].length,
    unchecked: [...text.matchAll(/@unchecked\s+Sendable\b/g)].length }
})
for (const target of ['Sources', 'iOS', 'Shared']) {
  const group = files.filter(file => file.target === target)
  const sum = key => group.reduce((n, file) => n + file[key], 0)
  console.log(target, { files: group.length, lines: sum('lines'), detached: sum('detached'), unchecked: sum('unchecked') })
}
console.log('Explicit macOS store references', counts)
console.log('Total', Object.values(counts).reduce((a, b) => a + b, 0))
for (const { path, lines } of files.sort((a, b) => b.lines - a.lines).slice(0, 6)) console.log(lines, path)
