"""Role-safe evidence; never publishes engine strings or source identities."""
import collections
import json
import os
import sys
from support import aggregate, groups, stats, public_value, window, exit_status
from run import PRIVATE


def error_category(text):
    category = text.split(':', 1)[0].split(' (', 1)[0].lower()
    if category.startswith(('reader.', 'demux.')):
        return 'reader_or_demux'
    if category == 'decoder.video':
        return 'video_decoder'
    if category.startswith('decoder.'):
        return 'decoder'
    if category.startswith('render.'):
        return 'render'
    if category.startswith('thread.'):
        return 'thread'
    return 'unclassified_engine'


def media_summary(raw, native_exit_failed):
    rows=[]
    for phase in (p for p in raw['phases'] if p['action']=='playback'):
        key=(phase['sample'], phase['iteration'])
        es=[e for e in raw['media'] if (e.get('sample'),e.get('iteration'))==key]
        start,end=phase['start_us'],phase['end_us']
        states=[e for e in es if start<=e['t_us']<end and 'buffering' in e]
        state=phase.get('initial_buffering')
        elapsed=0 if state is not None else None
        last=start
        for event in states:
            if state and elapsed is not None:
                elapsed+=event['t_us']-last
            last,state=event['t_us'],event['buffering']
        if state and elapsed is not None:
            elapsed+=end-last
        errors=collections.Counter(error_category(e['error_text']) if 'error_text' in e else 'unclassified_engine'
                                   for e in es if 'error_text' in e or e.get('error') is True)
        rows.append(dict(sample=key[0],iteration=key[1],sustained_progress_observed=phase['result']=='ok',
            engine_errors_present=bool(errors),engine_error_categories=dict(errors),native_exit_failed=native_exit_failed,
            initial_buffering=phase.get('initial_buffering'),buffering_observed_us=elapsed,
            buffering_true_events=sum(e['buffering'] for e in states),buffering_false_events=sum(not e['buffering'] for e in states),
            position_events=sum('position_ms' in e for e in es),buffer_events=sum('buffer_ms' in e for e in es),
            rendered_first_frame_events_observed=sum(e.get('rendered_first_frame_event') is True for e in es),
            presented_first_frame='unavailable',codec='unavailable',hwdec='unavailable',video_fps='unavailable',dropped_frames='unavailable'))
    return rows


def report(label):
    if not label.replace('-','').isalnum():
        raise ValueError('invalid run alias')
    p=PRIVATE/label
    raw=json.loads((p/'output/raw.json').read_text())
    phases=aggregate(raw)
    rows=groups(raw)
    resources=json.loads((p/'resources.json').read_text())
    resource_summary={'samples':len(resources),'cpu_percent':stats([r['cpu_percent'] for r in resources if r['cpu_percent'] is not None]),'rss_bytes':stats([r['rss_bytes'] for r in resources])}
    for x in resource_summary.values():
        if isinstance(x,dict): x.pop('over_16670',None)
    inventory=json.loads((p/'inventory.json').read_text())
    native_exit_failed=bool(inventory['returncode'] or inventory.get('timeout'))
    log=(p/'runtime.log').read_text(errors='replace')
    startup={k:v for k,v in raw['events'][0].items() if k in ('profile','assertions','device_pixel_ratio','physical_width','physical_height')}
    renderer=p/'renderer.json'
    data={'phases':phases,'groups':rows,'resources_whole_process_run':resource_summary,
          'events':[startup,*raw['events'][1:]],'flutter_frames_total':len(raw['frames']),
          'renderer':json.loads(renderer.read_text()) if renderer.exists() else {},
          'media_event_counts':media_summary(raw,native_exit_failed),
          'run_exit':{'returncode':inventory['returncode'],'timeout':inventory.get('timeout',False),
                      'command_status':exit_status(inventory),'native_exit_failed':native_exit_failed,'snapshot_unchanged':inventory['snapshot_unchanged'],
                      'glib_gobject_critical_count':log.count('GLib-GObject-CRITICAL'),'native_mmap_einval_count':log.count('mmap failed: 22')}}
    public_value(data)
    (p/(label+'-numeric.json')).write_text(json.dumps(data,indent=2))
    lines=['# Real-library native profile measurements','',
           'Only successful measured phases are pooled. Warmups, failures and N/A remain in the numeric JSON.',
           'Mount is a 1.5 s observation after Dart endOfFrame (playback adds progress wait); search observes change and clear with 700/300 ms settling.',
           'Dart endOfFrame is not raster completion or presentation. Frame duration is not video FPS.','',
           '| Scene | Phase | OK / measured | Warmups | Frames | build p50/p95/max ms | raster p50/p95/max ms | total p50/p95/max ms | total >16.67ms |',
           '|---|---|---:|---:|---:|---|---|---|---:|']
    for row in rows:
        def fmt(key):
            values=row[key]
            return '/'.join('N/A' if values[k] is None else f'{values[k]/1000:.2f}' for k in ('p50','p95','max'))
        lines.append(f"| {row['scene']} | {row['action']} | {row['success_runs']}/{row['runs']} | {row['warmup_runs']} | {row['total_us']['n']} | {fmt('build_us')} | {fmt('raster_us')} | {fmt('total_us')} | {row['total_us']['over_16670']} |")
    (p/(label+'-table.md')).write_text(chr(10).join(lines)+chr(10))
    print(json.dumps({'phase_count':len(phases),'frame_count':len(raw['frames']),'groups':len(rows),'published':True}))


if __name__=='__main__':
    os.umask(0o077)
    report(sys.argv[1])
