"""Build portable, read-only audit artifacts from audit_rco_catalog.py output."""
import collections
import csv
import datetime
import hashlib
import html
import json
from pathlib import Path

from audit_rco_catalog import OUT, norm

# A bounded editorial shortlist: source title, catalogue year and cited creators
# were checked together. This does not claim inspection of every uploaded issue.
PICKS = {
    'The Good Asian (2021-)': 'Eisner limited-series winner; Harvey recognition and ALA top-ten volume. Pornsak Pichetshote / Alexandre Tefenkgi.',
    'Beneath the Trees Where Nobody Sees (2023-)': 'Patrick Horvath original series; Harvey Book of the Year 2025, ALA top ten and critics lists. The 2025 sequel is a separate recommendation.',
    'The Many Deaths of Laila Starr (2021-)': 'Ram V / Filipe Andrade; ALA selection and substantial critics-list support.',
    'Do A Powerbomb (2022-)': 'Daniel Warren Johnson original miniseries; Eisner recognition and critics-list support.',
    'The Human Target (2021-)': 'Tom King / Greg Smallwood miniseries; Eisner winner, ALA selection and critics-list support.',
    'Mister Miracle (2017-)': 'Tom King / Mitch Gerads miniseries; Eisner Best Limited Series 2019. Do not extend to other Mister Miracle titles.',
    'Giant Days (2015-)': 'John Allison series; Eisner Best Continuing Series and Best Humor Publication 2019.',
    'Monstress (2015-)': 'Marjorie Liu / Sana Takeda; Eisner Best Continuing Series 2018 and Harvey Book of the Year 2018.',
    'Pulp (2020)': 'Ed Brubaker / Sean Phillips standalone; Eisner Best Graphic Album—New 2021.',
    'MONSTERS (2021)': 'Barry Windsor-Smith graphic novel; Eisner Best Graphic Album—New 2022 and critics-list support.',
    'Catwoman: Lonely City (2021-)': 'Cliff Chiang miniseries; ALA selection and critics-list support.',
    'Supergirl: Woman of Tomorrow (2021-)': 'Tom King / Bilquis Evely original miniseries; critics-list support in 2021 and 2022. Keep the separate 2024 catalogue entry under edition review.',
    'Fantastic Four: Full Circle (2022)': 'Alex Ross standalone; ALA selection and critics-list support. This does not recommend every Fantastic Four run.',
    'Wonder Woman Historia: The Amazons (2021-)': 'Kelly Sue DeConnick series; ALA selection and critics-list support. The Eisner single-issue award alone would not justify the whole series.',
    "Superman's Pal Jimmy Olsen (2019-)": 'Matt Fraction / Steve Lieber series; Eisner Best Limited Series and Best Humor Publication 2021.',
    'Rare Flavours (2023-)': 'Ram V / Filipe Andrade; ALA top ten and critics-list support.',
    'The Deviant (2023-)': 'James Tynion IV / Joshua Hixson; ALA top-ten volume and critics lists. Top-ten recognition concerns volume 1.',
    'The Department of Truth (2020-)': 'James Tynion IV / Martin Simmonds original series; ALA and critics lists. Separate 2022 catalogue entry remains under edition review.',
    'Strange Adventures (2020-)': 'Tom King / Mitch Gerads / Evan Shaner miniseries; ALA selection and critics lists.',
    'Step by Bloody Step (2022-)': 'Si Spurrier / Matías Bergara; ALA selection and critics lists.',
    'Eight Billion Genies (2022-)': 'Charles Soule / Ryan Browne miniseries; critics-list support across two years.',
    '20th Century Men (2022-)': 'Deniz Camp / Stipan Morian; critics-list support across two years.',
    'Ultimate Spider-Man (2024-)': 'Jonathan Hickman / Marco Checchetto run independently recommended by the 2024 and 2025 critics lists; this is not evidence transferred from the older Bendis series.',
    'The Ultimates (2024-)': 'Deniz Camp-led run independently recommended by the 2024 and 2025 critics lists; keep distinct from earlier Ultimates incarnations.',
    'Absolute Batman (2024-)': 'Scott Snyder / Nick Dragotta; strong 2024–2025 critics-list support and Eisner Best Continuing Series 2026. Annual #1 has separate issue recognition.',
    'Absolute Wonder Woman (2024-)': 'Kelly Thompson / Hayden Sherman; strong critics-list support and Eisner Best New Series 2025.',
    'Absolute Martian Manhunter (2025-)': 'Deniz Camp / Javier Rodríguez; leading 2025 critics-list support and Eisner Best Limited Series 2026.',
    'Assorted Crisis Events (2025-)': 'Deniz Camp / Eric Zawadzki; strong 2025 critics-list support and Eisner Best New Series 2026.',
    'The Power Fantasy (2024-)': 'Kieron Gillen / Caspar Wijngaard; substantial critics-list support in 2024 and 2025.',
    'Batman: Dark Patterns (2024-)': 'Dan Watters / Hayden Sherman miniseries; substantial 2025 critics-list support.',
    'Helen of Wyndhorn (2024-)': 'Tom King / Bilquis Evely; critics-list support in 2024 and 2025.',
    'Zatanna: Bring Down The House (2024-)': 'Mariko Tamaki / Javier Rodríguez; Eisner Best Limited Series 2025 and critics lists.',
    "Batman / Superman: World's Finest (2022-)": 'Mark Waid / Dan Mora series; critics-list support in 2022–2024.',
    'Batman and Robin: Year One (2024-)': 'Mark Waid / Chris Samnee; critics-list support in 2024 and 2025.',
    'Dawnrunner (2024-)': 'Ram V / Evan Cagle; critics-list support in 2024.',
    'Avengers: Twilight (2024-)': 'Chip Zdarsky / Daniel Acuña miniseries; critics-list support in 2024.',
    'W0rldtr33 (2023-)': 'James Tynion IV / Fernando Blanco; critics-list support in 2023.',
    'Grommets (2024-)': 'Rick Remender / Brian Posehn / Brett Parson; critics-list support in 2024.',
    'Local Man (2023-)': 'Tim Seeley / Tony Fleecs; critics-list support in 2023 and 2024.',
    'Squire (2022)': 'Nadia Shammas / Sara Alfageeh graphic novel; Harvey recognition and critics-list support.',
    'Night Fever (2023)': 'Ed Brubaker / Sean Phillips; critics-list support in 2023.',
    'Houses of the Unholy (2024)': 'Ed Brubaker / Sean Phillips; critics-list support in 2024.',
    'The Enfield Gang Massacre (2023-)': 'Chris Condon / Jacob Phillips miniseries; critics-list support in 2023.',
    'That Texas Blood (2020-)': 'Chris Condon / Jacob Phillips; ALA selection and critics lists.',
    'The Sacrificers (2023-)': 'Rick Remender / Max Fiumara; ALA selection and critics-list support.',
}


def main():
    rows = json.loads((OUT/'catalog-audit.json').read_text())
    evidence = json.loads((OUT/'evidence.json').read_text())
    sources = json.loads((OUT/'sources.json').read_text())
    errors = json.loads((OUT/'source-errors.json').read_text())
    assert not errors, errors
    by_title = {r['title']: r for r in rows}
    assert set(PICKS) <= set(by_title), set(PICKS)-set(by_title)
    for r in rows:
        r['review_note'] = ''
        if r['title'] in PICKS:
            assert r['evidence'] and not r['currently_curated'] and r['url']
            r['status'] = 'shortlisted'
            r['review_note'] = PICKS[r['title']]
        elif r['status'] == 'candidate':
            r['review_note'] = 'Possible addition from a title match; inspect source creators and edition before applying curation.'
        elif r['status'] == 'needs_review':
            r['review_note'] = 'Ambiguous reboot, duplicate catalogue title, collection, volume, issue, or publication year. Recognition may apply to only part of this entry or another run.'
        elif r['status'] == 'no_source_match':
            r['review_note'] = 'No match in this defined source pool. This is not a quality judgement or a recommendation to exclude.'
        else:
            r['review_note'] = 'Already in the installed curated selection; retained regardless of this audit’s evidence.'
    counts = dict(collections.Counter(r['status'] for r in rows))
    snapshot_path = Path('/tmp/rco-audit-current.json')
    snapshot = json.loads(snapshot_path.read_text())
    metadata = {
        'audit_date': '2026-12-11',
        'catalog_count': len(rows), 'source_page_count': len(sources),
        'evidence_record_count': len(evidence), 'counts': counts,
        'snapshot_sha256': hashlib.sha256(snapshot_path.read_bytes()).hexdigest(),
        'catalog_last_synced_utc': datetime.datetime.fromtimestamp(snapshot['catalog']['lastSyncedAt'],datetime.timezone.utc).isoformat(),
        'method': 'Every cached catalogue entry was compared to normalized source titles and constrained article, volume, issue and edition aliases. No broad fuzzy matching or full catalogue recrawl. Shortlist checked against catalogue title/year and source creators; individual uploaded files were not inspected.',
        'limitations': [
            'Sources are a defined sample, not all worthwhile comics. Catalogue is the saved snapshot, not a new crawl.',
            'Source pool: Eisner book/series/collection/issue awards from 1980s through current 2026 page; ALA adult lists 2021–2024; selected Harvey winner categories; combined critics lists 2021–2025.',
            'Eisner and Harvey recognition is category-specific; an issue, volume or reprint award does not endorse an entire franchise.',
            'Critics counts mean appearances in the compiler’s best-of lists, not reader ratings, unique critics or statistically independent votes. Years and source families overlap; counts are not added together.',
            'The combined lists sometimes merge volumes/issues under a series title. Source creators and publication year must determine the intended run.',
            'Unmatched sources can reflect alternate titles or editions, not necessarily a missing catalogue work. No-source-match catalogue entries may still be excellent.',
            'The audit itself did not change installed app data. Results compare against the original 54-entry curated selection; recommendations may subsequently be installed separately. Only the bounded shortlist received an editorial title/year review; other matches remain leads.'
        ],
    }
    (OUT/'audit-results.json').write_text(json.dumps(dict(metadata=metadata,rows=rows),ensure_ascii=False,indent=2))
    (OUT/'summary.json').write_text(json.dumps(metadata,ensure_ascii=False,indent=2))
    decisions=[dict(id=r['id'],title=r['title'],url=r['url'],note=r['review_note']) for r in rows if r['status']=='shortlisted']
    (OUT/'shortlist.json').write_text(json.dumps(decisions,ensure_ascii=False,indent=2))
    def safe_cell(v):
        s=str(v)
        return "'"+s if s[:1] in ('=','+','-','@') else s
    with (OUT/'catalog-audit.csv').open('w',newline='',encoding='utf-8-sig') as f:
        w=csv.writer(f);w.writerow(['id','title','status','currently_curated','catalogue_url','source_families','max_critic_list_mentions_in_one_year','review_note','evidence'])
        for r in rows:
            ev=' | '.join(f"{e['year']}: {e['category']}: {e['title']} — {e['creators']} — {e['source_url']}" for e in r['evidence'])
            w.writerow(map(safe_cell,[r['id'],r['title'],r['status'],r['currently_curated'],r['url'],', '.join(r['source_families']),r['max_critic_mentions'],r['review_note'],ev]))
    matched = {(e['source_id'],e['title'],e['category'],e['year']) for r in rows for e in r['evidence']}
    gaps = [e for e in evidence if (e['source_id'],e['title'],e['category'],e['year']) not in matched]
    (OUT/'unmatched-source-evidence.json').write_text(json.dumps(gaps,ensure_ascii=False,indent=2))
    with (OUT/'unmatched-source-evidence.csv').open('w',newline='',encoding='utf-8-sig') as f:
        keys=['title','year','creators','category','scope','mentions','source_url']
        w=csv.writer(f);w.writerow(keys)
        for e in gaps:w.writerow(safe_cell(e[k] if e[k] is not None else '') for k in keys)
    data=json.dumps(dict(metadata=metadata,rows=rows,sources=sources),ensure_ascii=False).replace('<','\\u003c')
    page='''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>ReadComicsOnline catalogue audit · 11 December 2026</title>
<style>:root{color-scheme:light dark;font:16px/1.55 system-ui}body{max-width:1100px;margin:40px auto;padding:0 22px}h1{line-height:1.15}a{color:#3387ce}header p{max-width:85ch}.stats{display:flex;gap:12px;flex-wrap:wrap}.stats span{border:1px solid #8886;padding:12px;border-radius:8px}label{display:inline-block;margin:8px 18px 8px 0}input,select,button{font:inherit;padding:8px}input{width:300px;max-width:80vw}article{padding:20px 0;border-bottom:1px solid #8885}h2{font-size:1.2rem;margin:0}.tag{font-size:.8rem;color:#888}summary{cursor:pointer}li{margin:8px 0}.note{color:#888}footer{margin:30px 0}button:disabled{opacity:.4}#resultCount{margin:10px 0}.pagination{display:flex;align-items:center;gap:14px;margin:20px 0}</style>
<header><p>Independent reading-list audit · 11 December 2026</p><h1>What should we add to ReadComicsOnline’s curated selection?</h1>
<p>Every entry in the saved catalogue was compared with award winners, library selections and combined critics’ lists. The shortlist identifies promising additions already represented in the catalogue. Other matches still need review of the run or edition.</p>
<p><strong>This report compares against the original 54-entry curated selection.</strong> Recommendations can subsequently be installed separately. “No source match” means no match in this research sample; it does not mean a comic is not worth reading.</p><div class="stats" id="stats"></div>
<p id="snapshot" class="note"></p>
<details><summary>Method, scope and limitations</summary><p id="method"></p><ul id="limitations"></ul><p>Export: <a href="catalog-audit.csv">all catalogue rows (CSV)</a> · <a href="audit-results.json">annotated audit (JSON)</a> · <a href="shortlist.json">shortlist (JSON)</a> · <a href="unmatched-source-evidence.csv">source recommendations with no catalogue match (CSV)</a>. The latter are search leads, not confirmed absences.</p></details>
<details><summary>Research sources and provenance</summary><ul id="sources"></ul><p>Source hashes and retrieval paths: <a href="sources.json">sources.json</a>. No source fetch failed.</p></details></header>
<hr><label>Show <select id="status"><option value="shortlisted">Recommended additions</option><option value="candidate">Other possible additions</option><option value="needs_review">Run / edition review</option><option value="already_curated">Already curated</option><option value="no_source_match">No source match</option><option value="all">Entire catalogue</option></select></label>
<label>Search <input id="query" type="search" placeholder="Title or credited creator"></label>
<label>Source <select id="family"><option value="">All sources</option><option value="eisner">Eisner</option><option value="harvey">Harvey</option><option value="ala">ALA</option><option value="consensus">Combined critics lists</option></select></label>
<p id="resultCount" role="status" aria-live="polite"></p><main id="results"></main><nav class="pagination" aria-label="Results pages"><button id="prev">Previous</button><span id="page"></span><button id="next">Next</button></nav>
<footer>Read-only audit. Catalogue URLs refer to the saved series records; uploads and live availability were not individually verified.</footer>
<script id="audit-data" type="application/json">__DATA__</script><script>
const data=JSON.parse(document.getElementById('audit-data').textContent),$=id=>document.getElementById(id);
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const safeURL=s=>/^https?:\\/\\//i.test(s||'')?esc(s):'#';
const names={shortlisted:'Recommended addition',candidate:'Possible addition',needs_review:'Run / edition review',already_curated:'Already curated',no_source_match:'No source match'};
$('stats').innerHTML=Object.entries(data.metadata.counts).map(([k,v])=>`<span><strong>${v.toLocaleString()}</strong> ${names[k]}</span>`).join('');
$('snapshot').textContent=`${data.metadata.catalog_count.toLocaleString()} cached entries · last synced ${data.metadata.catalog_last_synced_utc.slice(0,10)} UTC · ${data.metadata.source_page_count} source pages · ${data.metadata.evidence_record_count.toLocaleString()} extracted recognition records`;
$('method').textContent=data.metadata.method;
$('limitations').innerHTML=data.metadata.limitations.map(s=>`<li>${esc(s)}</li>`).join('');
$('sources').innerHTML=data.sources.map(s=>`<li><a href="${safeURL(s.url)}" target="_blank" rel="noopener noreferrer">${esc(s.label)}</a></li>`).join('');
let page=0, filtered=[],size=40;
const searchable=data.rows.map(r=>(r.title+' '+r.evidence.map(e=>e.creators).join(' ')).toLowerCase());
function filter(){const q=$('query').value.toLowerCase(),status=$('status').value,family=$('family').value;
filtered=data.rows.filter((r,i)=>(status==='all'||r.status===status)&&(!family||r.source_families.includes(family))&&(!q||searchable[i].includes(q)));
filtered.sort((a,b)=>b.source_families.length-a.source_families.length||b.max_critic_mentions-a.max_critic_mentions||a.title.localeCompare(b.title));page=0;render();}
function render(){const max=Math.max(1,Math.ceil(filtered.length/size));$('resultCount').textContent=`${filtered.length.toLocaleString()} matching entries`;
$('results').innerHTML=filtered.slice(page*size,(page+1)*size).map(r=>`<article><p class="tag">${esc(names[r.status])} · ${esc(r.source_families.join(' / '))}</p><h2><a href="${safeURL(r.url)}" target="_blank" rel="noopener noreferrer">${esc(r.title)}</a></h2><p>${esc(r.review_note)}</p>${r.evidence.length?`<details><summary>${r.evidence.length} source records${r.max_critic_mentions?' · up to '+r.max_critic_mentions+' combined-list mentions in one year':''}</summary><ul>${r.evidence.map(e=>`<li><a href="${safeURL(e.source_url)}" target="_blank" rel="noopener noreferrer">${esc(e.year)} · ${esc(e.category)}</a>: ${esc(e.title)} <span class="note">(${esc(e.scope)})</span><br>${esc(e.creators)}${e.mentions?' · '+e.mentions+' list mentions':''}</li>`).join('')}</ul></details>`:''}</article>`).join('');
$('page').textContent=`Page ${page+1} of ${max}`;$('prev').disabled=page===0;$('next').disabled=page>=max-1;}
let timer;$('query').addEventListener('input',()=>{clearTimeout(timer);timer=setTimeout(filter,120)});['status','family'].forEach(id=>$(id).addEventListener('change',filter));$('prev').onclick=()=>{page--;render()};$('next').onclick=()=>{page++;render()};filter();
</script></html>'''
    (OUT/'index.html').write_text(page.replace('__DATA__',data))
    assert len(rows)==9690 and counts['already_curated']==54
    assert len(decisions)==len(PICKS)
    print(json.dumps(metadata,indent=2))


if __name__=='__main__':
    main()
