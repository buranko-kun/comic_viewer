"""Read-only catalogue audit against public award/library/critical-consensus sources."""
from pathlib import Path
import concurrent.futures, hashlib, json, re, datetime, warnings, time, html, unicodedata, csv, difflib, collections, sys
warnings.filterwarnings('ignore', message='urllib3 v2 only supports OpenSSL')
import requests
from bs4 import BeautifulSoup

ROOT=Path(__file__).resolve().parents[1]
CACHE=ROOT/'.local-backups/rco-audit-sources-20261211'
OUT=ROOT/'audits/readcomicsonline/2026-12-11'
CACHE.mkdir(parents=True,exist_ok=True);OUT.mkdir(parents=True,exist_ok=True)
SOURCES=[
 *[dict(id='eisner-'+d,kind='eisner',label='Eisner winners '+d,
        url='https://www.comic-con.org/awards/eisner-awards/past-recipients/'+path+'/')
   for d,path in [('1980s','past-recipients-1980s'),('1990s','past-recipients-1990s'),
                  ('2000s','past-recipients-2000s'),('2010s','past-recipenties-2010s'),('2020s','past-recipenties-2020s')]],
 dict(id='eisner-2026',kind='eisner-current',label='Eisner winners 2026',url='https://www.comic-con.org/awards/eisner-awards/'),
 *[dict(id='ala-'+str(y),kind='ala',label='ALA Best Graphic Novels for Adults '+str(y),url=f'https://www.ala.org/gncrt/lists/bgna-{y}') for y in range(2021,2025)],
 dict(id='harvey-previous',kind='harvey',label='Harvey Award winners',url='https://www.harveyawards.com/en-us/winners/previous-winners.html'),
 dict(id='harvey-2025',kind='harvey',label='Harvey Awards 2025',url='https://www.harveyawards.com/en-us/about/news/harvey-awards-reveal-2025-winners.html'),
 dict(id='consensus-2024',kind='consensus',label='Jamie Coville combined critics lists 2024',url='https://jamiecoville.com/blog/blog/2025/02/15/the-combined-best-comics-graphic-novels-of-2024/'),
 *[dict(id=f'consensus-{year}',kind='consensus',label=f'Jamie Coville combined critics lists {year}',
        url=f'https://jamiecoville.com/blog/blog/{date}/the-combined-best-comics-graphic-novels-of-{year}/')
   for year,date in [(2021,'2022/01/31'),(2022,'2023/03/04'),(2023,'2024/02/24'),(2025,'2026/03/15')]],
]

def fetch(source):
    path=CACHE/(source['id']+'.html')
    if not path.exists():
        for attempt in range(3):
            try:
                r=requests.get(source['url'],timeout=45,headers={'User-Agent':'ComicViewer catalogue research audit (read-only)'})
                r.raise_for_status();path.write_bytes(r.content);break
            except requests.RequestException:
                if attempt==2:raise
                time.sleep(2+attempt*2)
    source=dict(source,bytes=path.stat().st_size,sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                retrieved_url=source['url']+('?amp=1' if source['id']=='consensus-2023' else ''))
    return source

def norm(text):
    text=html.unescape(text).casefold().replace('&',' and ')
    return ''.join(c for c in unicodedata.normalize('NFKD',text) if c.isalnum())

def base_title(text):
    text=html.unescape(text)
    return re.sub(r'\s*\((?:19|20)\d{2}(?:\s*[-\u2013]\s*(?:(?:19|20)\d{2}|present)?)?\)\s*$', '',text,flags=re.I).strip()

BOOK_CATEGORIES=('best continuing','best limited','best new series','best graphic album','best publication for',
    'best reality','best graphic memoir','best humor','best u.s. edition','best adaptation from','best single issue','best one-shot',
    'best finite','best anthology','best archival collection','best serialized story','best story or single issue',
    'best black-and-white','best black and white','best title for','best title aimed','best comics publication')

def extract(source):
    soup=BeautifulSoup((CACHE/(source['id']+'.html')).read_bytes(),'html.parser')
    found=[]; year=None; category='';top=False;current=False
    def add(title,category,year,creators='',scope='work',count=None):
        title=re.sub(r'\s+',' ',title).strip(' .,\u00a0')
        if len(title)<2:return
        found.append(dict(title=title,category=category,year=year,creators=creators,scope=scope,
                          mentions=count,source_id=source['id'],source_url=source['url'],source_kind=source['kind']))
    kind=source['kind']
    if kind.startswith('eisner'):
        for el in soup.find_all(['h2','h3','li','p']):
            text=el.get_text(' ',strip=True)
            if el.name in ['h2','h3']:
                m=re.match(r'(\d{4}) Eisner Awards',text)
                if m:year=int(m[1])
                if kind=='eisner-current':current=text=='Eisner Award Winners 2026';year=2026
                continue
            if not year or (kind=='eisner-current' and not current):continue
            m=re.match(r'(Best [^:]+):\s*(.*)',text,re.I)
            if not m or not m[1].lower().startswith(BOOK_CATEGORIES):continue
            category,body=m.groups()
            split=re.split(r',?\s+by\s+',body,maxsplit=1,flags=re.I)
            creator=split[1] if len(split)>1 else ''
            emph=el.find_all(['em','i'])
            titles=[x.get_text(' ',strip=True) for x in emph] or [split[0]]
            scope='issue' if any(x in category.lower() for x in ['single issue','one-shot']) else 'work'
            if 'serialized story' in category.lower():scope='arc'
            if 'archival' in category.lower():scope='collection'
            for title in titles:
                if len(title)>160:continue
                if scope in ['issue','arc']:
                    issue=re.search(r'#\s*\d+(?:[–\-]\d+)?',body)
                    if issue and '#' not in title:title+=' '+issue[0]
                add(title,category,year,creator,scope)
    elif kind=='ala':
        year=int(source['id'][-4:])
        for el in soup.find_all(['h2','h3','p']):
            text=el.get_text(' ',strip=True)
            if el.name in ['h2','h3']:
                if 'Top Ten' in text:top=True;current=True
                elif 'Official List' in text:top=False;current=True
                elif current and el.name=='h2':current=False
                continue
            if not current or not re.search(r'Written by|Written and|Art by|Illustrated by',text,re.I):continue
            title=el.find(['strong','b'])
            if not title:continue
            title=title.get_text(' ',strip=True)
            creators=re.search(r'(?:Written by|Written and illustrated by)\s+([^\.]+)',text,re.I)
            add(title,'ALA top ten' if top else 'ALA official selection',year,creators[1] if creators else '',
                'volume' if re.search(r'\b(?:Volume|Book)\s+\d',title,re.I) else 'work')
    elif kind=='consensus':
        year=int(source['id'][-4:])
        for table in soup.find_all('table'):
            if 'Book Title' not in table.get_text(' ',strip=True):continue
            for tr in table.find_all('tr'):
                cells=[c.get_text(' ',strip=True) for c in tr.find_all(['td','th'])]
                if len(cells)<4 or not cells[1].isdigit():continue
                add(cells[0],'Combined critics lists',year,cells[2]+'; '+cells[3],count=int(cells[1]),scope='run')
    elif kind=='harvey':
        for el in soup.find_all(['h2','li']):
            text=el.get_text(' ',strip=True)
            if el.name=='h2':category=text;continue
            if source['id']=='harvey-2025':
                m=re.match(r'(Book of the Year|Best Children.s Book|Best Young Adult Book|Best Manga|Best International Book)\s*:\s*(.*)',text,re.I)
                if m:
                    parts=re.split(r'\s+by\s+',m[2].split('; translated')[0],flags=re.I)
                    if len(parts)>1:add(' by '.join(parts[:-1]),m[1],2025,parts[-1])
            elif category in ['Book of the Year Award',"Best Children's or Young Adult Book Award",'Best Manga Title Award','Best International Book Award','Best European Book Award']:
                m=re.match(r'(\d{4})\s+(.*)',text)
                emph=el.find(['i','em'])
                if m and emph:add(emph.get_text(' ',strip=True),category,int(m[1]),re.split(r'\s+by\s+',m[2],maxsplit=1)[-1])
    # ALA lists repeat their top ten in the official list. Keep one evidence row per work/source.
    unique={}
    for item in found:
        key=(norm(item['title']),item['category'] if not kind=='ala' else '',item['year'])
        if key not in unique or item['category']=='ALA top ten':unique[key]=item
    return list(unique.values())

def evidence_aliases(e):
    title=e['title']
    result={norm(title):'exact title'}
    def put(value,reason):
        if value and len(norm(value))>=4:result.setdefault(norm(value),reason)
    put(re.sub(r'^The\s+','',title,flags=re.I),'article variant')
    short=re.split(r',?\s+(?:vol(?:ume)?s?\.?|book)\s*\d',title,maxsplit=1,flags=re.I)[0]
    put(short,'volume within series')
    put(re.sub(r'\s*(?:hardcover|deluxe edition|omnibus|the complete collection)\s*$','',title,flags=re.I),'edition variant')
    put(re.sub(r'\s*#\d+.*$','',title),'specific issue within series')
    put(re.sub(r'\s+by\s+.*$','',title,flags=re.I),'creator-qualified title')
    return result

def compare(evidence):
    snapshot=json.loads(Path('/tmp/rco-audit-current.json').read_text())
    catalog=snapshot['catalog']['comics']
    counts=collections.Counter(norm(base_title(c['title'])) for c in catalog)
    by_key=collections.defaultdict(list)
    for i,e in enumerate(evidence):
        for key,rule in evidence_aliases(e).items():by_key[key].append((i,rule))
    rows=[]
    generic={'batman','superman','wonderwoman','daredevil','hawkeye','fantasticfour','spiderman','amazingspiderman','nightwing',
             'avengers','xmen','uncannyxmen','moonknight','doctorstrange','dracula','transformers','vision','runaways','lucifer',
             'shehulk','blackpanther','captainamerica','thor','theflash','flash','detectivecomics','actioncomics','conan'}
    for comic in catalog:
        title=base_title(comic['title']);key=norm(title)
        hits=list(by_key.get(key,[]))+list(by_key.get(norm(re.sub(r'^The\s+','',title,flags=re.I)),[]))
        dedup={i:rule for i,rule in hits}
        matches=[dict(evidence[i],match_rule=rule) for i,rule in dedup.items()]
        current=bool(comic.get('mustRead'))
        if current:status='already_curated'
        elif matches:status='candidate'
        else:status='no_source_match'
        if matches and not current:
            start=re.search(r'\((\d{4})',comic['title'])
            earliest=min(m['year'] for m in matches if m['year'])
            if key in generic or counts[key]>1 or (start and int(start[1])>earliest+1):status='needs_review'
            if all(m['scope'] in ['issue','volume','arc','collection'] or m['match_rule'] in ['volume within series','specific issue within series','creator-qualified title'] for m in matches):status='needs_review'
        families={('eisner' if m['source_kind'].startswith('eisner') else m['source_kind']) for m in matches}
        rows.append(dict(id=comic['id'],title=comic['title'],url=comic.get('pageString'),currently_curated=current,
                         status=status,source_families=sorted(families),evidence=matches,
                         max_critic_mentions=max([m['mentions'] or 0 for m in matches]+[0])))
    assert len(rows)==9690 and len({r['id'] for r in rows})==len(rows)
    return rows

if __name__=='__main__':
    missing=[];results=[]
    if '--offline' in sys.argv:
        for source in SOURCES:
            if (CACHE/(source['id']+'.html')).exists():results.append(fetch(source))
            else:missing.append(dict(source,error='Not in local research cache'))
    else:
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            jobs={pool.submit(fetch,s):s for s in SOURCES}
            for future in concurrent.futures.as_completed(jobs):
                try:results.append(future.result())
                except Exception as error:missing.append(dict(jobs[future],error=str(error)))
        results.sort(key=lambda s:s['id'])
    (OUT/'source-errors.json').write_text(json.dumps(missing,indent=2))
    (OUT/'sources.json').write_text(json.dumps(results,indent=2))
    evidence=[e for source in results for e in extract(source)]
    (OUT/'evidence.json').write_text(json.dumps(evidence,ensure_ascii=False,indent=2))
    rows=compare(evidence)
    (OUT/'catalog-audit.json').write_text(json.dumps(rows,ensure_ascii=False,indent=2))
    for source in results:print(source['id'],len([e for e in evidence if e['source_id']==source['id']]))
    print(dict(collections.Counter(r['status'] for r in rows)))
