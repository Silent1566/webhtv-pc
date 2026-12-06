import importlib.util
import pathlib
import tempfile
import unittest
import json

spec = importlib.util.spec_from_file_location('support', pathlib.Path(__file__).with_name('support.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

class SupportTests(unittest.TestCase):
    def test_late_delivery_uses_frame_start(self):
        frames = [{'vsync_us': 9, 'build_us': 5}, {'vsync_us': 10, 'build_us': 10}, {'vsync_us': 19, 'build_us': 20}, {'vsync_us': 20, 'build_us': 99}]
        self.assertEqual([f['build_us'] for f in m.window(frames, 10, 20)], [10, 20])
    def test_nearest_rank_and_empty(self):
        self.assertEqual(m.stats([10,20,30,40,50])['p95'], 50)
        self.assertEqual(m.stats([]), {'n': 0, 'p50': None, 'p95': None, 'max': None, 'over_16670': 0})
    def test_privacy_rejects_payload(self):
        with self.assertRaises(ValueError): m.public_value({'result': 'sensitive-value'})
        m.public_value({'result': 'ok', 'count': 4})
    def test_profile_copy_isolated_and_sanitized(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp); src=root/'snapshot'; dst=root/'probe'/'run'
            f=src/'config'/'webhtv-pc'/'settings.json'; f.parent.mkdir(parents=True)
            f.write_text(json.dumps({'sync':{'realtime':{'enabled':True}},'webdav':{'secret':'private'},'following':{'enabled':True},'update':{'autoCheck':True},'player':{'volume':44}}))
            before=f.read_bytes(); m.prepare(src,dst)
            self.assertEqual(f.read_bytes(),before)
            settings=json.loads((dst/'config'/'webhtv-pc'/'settings.json').read_text())
            self.assertFalse(settings['sync']['realtime']['enabled'])
            self.assertEqual(settings['webdav'],{})
            self.assertEqual(settings['player']['volume'],44)
            with self.assertRaises(ValueError): m.prepare(src,src/'bad')

class MeasurementTests(unittest.TestCase):
    def test_failed_frames_excluded_from_success_groups(self):
        phases=[dict(scene='history',action='mount',kind='measured',result=r,start_us=i*10,end_us=i*10+10) for i,r in enumerate(['ok','failed','not_applicable'])]
        phases.append(dict(phases[0],kind='warmup',start_us=30,end_us=40))
        frames=[dict(vsync_us=i*10,build_us=i,raster_us=i,total_us=i) for i in range(4)]
        row=m.groups(dict(phases=phases,frames=frames))[0]
        self.assertEqual((row['runs'],row['success_runs'],row['warmup_runs']),(3,1,1))
        self.assertEqual(row['total_us']['n'],1)
        self.assertEqual(row['results'],dict(ok=1,failed=1,not_applicable=1))

    def test_buffering_window_and_unknown_initial_state(self):
        from report import media_summary
        phase=dict(action='playback',result='ok',sample='sample-01',iteration=0,start_us=10,end_us=40,initial_buffering=True)
        events=[dict(sample='sample-01',iteration=0,t_us=t,buffering=v) for t,v in [(5,True),(15,False),(25,True),(40,False)]]
        events.append(dict(sample='sample-01',iteration=0,t_us=30,error_text='decoder.audio: private detail'))
        raw=dict(phases=[phase],media=events)
        row=media_summary(raw,True)[0]
        self.assertEqual(row['buffering_observed_us'],20)
        self.assertEqual(row['engine_error_categories'],dict(decoder=1))
        self.assertTrue(row['sustained_progress_observed'] and row['engine_errors_present'] and row['native_exit_failed'])
        phase['initial_buffering']=None
        self.assertIsNone(media_summary(raw,False)[0]['buffering_observed_us'])

    def test_exit_status(self):
        self.assertEqual(m.exit_status(dict(returncode=0,snapshot_unchanged=True)),0)
        self.assertEqual(m.exit_status(dict(returncode=-6,snapshot_unchanged=True)),134)
        self.assertEqual(m.exit_status(dict(returncode=0,timeout=True,snapshot_unchanged=True)),124)
        self.assertNotEqual(m.exit_status(dict(returncode=0,snapshot_unchanged=False)),0)

if __name__ == '__main__': unittest.main()
