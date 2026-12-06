"""Private preparation and timestamp-window aggregation. No profile values printed."""
import hashlib
import json
import math
import os
from pathlib import Path
import shutil

SAFE = {'ok','failed','unavailable','timeout','blocked','not_applicable','warmup','measured','history','favorites','browse','mount','scroll','search','resolve','playback','seek','setup','mpv','mdk','dependency_unavailable','no_context','no_target','no_progress','no_video','no_seek','no_result','native_error','profile','software','dark','disposing','complete'}

def public_value(value):
    if isinstance(value,dict):
        for v in value.values(): public_value(v)
    elif isinstance(value,list):
        for v in value: public_value(v)
    elif isinstance(value,str) and value not in SAFE and not (value.startswith('sample-') and value[7:].isdigit()):
        raise ValueError('unapproved public string')

def window(frames,start,end):
    return [f for f in frames if start <= f['vsync_us'] < end]

def stats(values):
    v=sorted(values); n=len(v)
    return {'n':n,'p50':v[math.ceil(n*.5)-1] if n else None,'p95':v[math.ceil(n*.95)-1] if n else None,'max':v[-1] if n else None,'over_16670':sum(x>16670 for x in v)}

def hashes(root):
    return {str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(root.rglob('*')) if p.is_file()}

def prepare(src,dst):
    src=Path(src).resolve(); dst=Path(dst).resolve()
    if dst==src or src in dst.parents or dst in src.parents or dst.exists(): raise ValueError('unsafe destination')
    before=hashes(src)
    dst.mkdir(parents=True,mode=0o700)
    for segment in ('config','data'):
        if (src/segment).exists(): shutil.copytree(src/segment,dst/segment)
    for segment in ('home','cache','state','runtime','tmp','output'): (dst/segment).mkdir(mode=0o700)
    settings=dst/'config/webhtv-pc/settings.json'
    s=json.loads(settings.read_text())
    s.setdefault('sync',{}).setdefault('realtime',{})['enabled']=False
    for key in ('serverEnabled','pushEnabled','receivePushEnabled','settingsSyncEnabled'): s['sync'][key]=False
    s['webdav']={}
    s.setdefault('following',{})['enabled']=False
    s.setdefault('update',{})['autoCheck']=False
    # Account sessions are not needed for library images or source resolution.
    s.pop('tmdbAccount',None)
    settings.write_text(json.dumps(s,ensure_ascii=False))
    android=dst/'config/webhtv-pc/android_connections.json'
    if android.exists(): android.write_text(json.dumps({'version':1,'records':[]}))
    for p in dst.rglob('*'): p.chmod(0o700 if p.is_dir() else 0o600)
    if before!=hashes(src): raise RuntimeError('snapshot changed')
    (dst/'input-hashes.json').write_text(json.dumps(before,indent=2)); (dst/'input-hashes.json').chmod(0o600)

def exit_status(inventory):
    if inventory.get('timeout'): return 124
    if not inventory.get('snapshot_unchanged'): return 1
    code=inventory.get('returncode')
    return (128-code if code<0 else code) if code is not None else 1


def groups(raw):
    from collections import Counter
    rows=[]
    for scene,action in sorted({(p['scene'],p['action']) for p in raw['phases']}):
        phases=[p for p in raw['phases'] if (p['scene'],p['action'])==(scene,action)]
        measured=[p for p in phases if p['kind']=='measured']
        ok=[p for p in measured if p['result']=='ok']
        frames=[f for p in ok for f in window(raw['frames'],p['start_us'],p['end_us'])]
        rows.append(dict(scene=scene,action=action,runs=len(measured),success_runs=len(ok),
                         warmup_runs=len(phases)-len(measured),results=dict(Counter(p['result'] for p in measured)),
                         warmup_results=dict(Counter(p['result'] for p in phases if p['kind']=='warmup')),
                         phase_us=stats([p['end_us']-p['start_us'] for p in ok]),
                         **{key:stats([f[key] for f in frames]) for key in ['build_us','raster_us','total_us']}))
    return rows


def aggregate(raw):
    result=[]
    for phase in raw['phases']:
        sample={k:v for k,v in phase.items() if k not in ('start_us','end_us')}
        f=window(raw['frames'],phase['start_us'],phase['end_us'])
        sample['duration_us']=phase['end_us']-phase['start_us']
        sample['frame_count']=len(f)
        for metric in ('build_us','raster_us','total_us'): sample[metric]=stats([x[metric] for x in f])
        result.append(sample)
    public_value(result)
    return result
