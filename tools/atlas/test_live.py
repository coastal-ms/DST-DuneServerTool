"""Live intent survives service/bundle recovery; only explicit controls change it."""
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2] / 'app/tools/DuneAtlas'
sys.path.insert(0, str(ROOT))
import atlas_live
import atlas_preferences


def service(root, settings):
    root.mkdir(exist_ok=True)
    for filename in ('server.py', 'inspect-reflection.py', 'remote.ps1', 'bounded-memory.py'):
        shutil.copyfile(ROOT / filename, root / filename)
    with patch.dict(os.environ, {'DST_ATLAS_APP_ROOT': str(root), 'DST_ATLAS_SNAPSHOT_ROOT': str(root), 'DST_ATLAS_PREFERENCES_ROOT': str(settings)}):
        spec = importlib.util.spec_from_file_location('live_fixture', root / 'server.py')
        value = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(value)
    return value


def action(value, path, payload=None, timing="local"):
    raw=json.dumps(payload or {}).encode()
    statuses = []
    request = types.SimpleNamespace(path=path+'?key='+value.KEY, server=types.SimpleNamespace(server_port=1234),
        headers={'Host':'127.0.0.1:1234','Content-Type':'application/json','Content-Length':str(len(raw)),'X-DST-Atlas-Timing':timing},
        rfile=io.BytesIO(raw), wfile=io.BytesIO(), send_error=lambda code,*args: statuses.append(code),
        send_response=lambda code: statuses.append(code), send_header=lambda *args: None, end_headers=lambda: None)
    with patch.object(value.atlas_process, 'reset'), patch.object(value.atlas_process, 'cancel'), patch.object(value, 'capture_static_files'):
        value.Handler.do_POST(request)
    return statuses[0]


class LiveIntentTests(unittest.TestCase):
    def test_guest_raw_transport_and_database_need_no_intermediate_files(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            adapter=types.SimpleNamespace(query=lambda sql:types.SimpleNamespace(returncode=0,stdout='{"readOnly":"on"}'),
                observe=lambda cmd,data,timeout:types.SimpleNamespace(returncode=0,stdout=data))
            with patch.object(s.atlas_process,'guest_adapter',return_value=adapter), patch.object(s.atlas_process,'_cancelled',threading.Event()), patch.object(s.atlas_process,'run',side_effect=AssertionError):
                s.collect_once()
                self.assertTrue(s.state['connected'])
                self.assertFalse((s.ROOT/'latest-query.json').exists())
                self.assertEqual(s.atlas_process.read_batch('cat',bytes(range(256))).stdout,bytes(range(256)))

    def test_static_marker_fallback_and_no_viewer_discovery(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            classify=s.atlas_runtime.marker_type
            for asset,expected in [('EcoLab','Ecolab'),('Cave','Cave'),('ShipWreck','Shipwreck'),('Other','None')]:
                site=dict(type='None',configAsset='StaticMarker_'+asset,overrideType=False)
                self.assertEqual(classify(site),expected)
                self.assertEqual(classify(dict(site,overrideType=True)),'None')
                self.assertEqual(classify(dict(site,type='Taxi')),'Taxi')
            s.PARALLEL_MAPS=s.live_enabled=True
            s.pending_places.add('DeepDesert')
            self.assertIn('pois',s.continuous_jobs())
            with patch.object(s.atlas_runtime,'collect_pois') as observe:
                s.collect_pois_once()
                observe.assert_called_once_with(s.ROOT,s.ROOT)
            self.assertNotIn('pois',s.continuous_jobs())
            self.assertIn('placesUpdatedAt',s.state)

    def test_worm_change_does_not_freeze_other_live_layers(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            s.state['haggaNative']=dict(systems=[dict(name='SandwormSubsystem')])
            def read(native,**kwargs):
                if native['systems']:raise ValueError('Worm territories changed')
                return dict(items=[],vehicles=[dict(entityId='1')],players=[],storms=[])
            s.worm_readers['HaggaBasin']=types.SimpleNamespace(read=read)
            s.collect_worms_once('HaggaBasin')
            self.assertTrue(s.state['haggaWormFeed']['wormsPending'])
            self.assertEqual(s.state['haggaWormFeed']['vehicles'],[dict(entityId='1')])
            self.assertIn('haggaNative',s.urgent_jobs)

    def test_restart_clears_old_positions_and_ready_rechecks_only_affected_region(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            s.PARALLEL_MAPS=True
            s.live_enabled=True
            s.state.update(mapsDisabled=False,haggaWormFeed=dict(pid=43,startTime='100'),wormFeed=dict(pid=42,startTime='99'))
            ids={'DeepDesert':(42,'99'),'HaggaBasin':(43,'101')}
            s.warm_finished.update(native=ids['DeepDesert'],haggaNative=ids['HaggaBasin'])
            s.queue_startup(ids,2)
            self.assertIsNone(s.state['haggaWormFeed'])
            self.assertEqual(s.state['wormFeed']['pid'],42)
            first={'servers':[dict(map='Survival_1',alive=True,ready=False)]}
            ready={'servers':[dict(map='Survival_1',alive=True,ready=True)]}
            s.queue_ready_maps(first,ready)
            self.assertEqual(s.warming,{'haggaNative':(43,'101')})
            s.warming.clear()
            s.queue_ready_maps(ready,ready)
            self.assertFalse(s.warming)

    def test_selected_map_prioritizes_vehicle_discovery_without_viewer_fanout(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            s.PARALLEL_MAPS=True
            s.state['haggaNative']={'pid':43}
            for viewer in ('first','second'):
                s.touch_viewer(viewer,dict(region='HaggaBasin',layers=['vehicles']))
            self.assertEqual(s.pending_vehicles,{'HaggaBasin'})
            with patch.object(s.atlas_runtime,'refresh_actor_cache',return_value=True) as discover:
                s.collect_actor_caches()
                discover.assert_called_once_with(s.REGIONS['HaggaBasin'].folder,s.state['haggaNative'],'vehicle')
            self.assertFalse(s.pending_vehicles)

    def test_guest_startup_batch_once_then_only_restarted_map(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            s.PARALLEL_MAPS=True
            s.live_enabled=True
            ids={'DeepDesert':(42,'100'),'HaggaBasin':(43,'101'),s.POLAR:(44,'102')}
            s.state['mapsDisabled']=True
            s.queue_startup(ids,1)
            self.assertFalse(s.warming)
            s.state['mapsDisabled']=False
            s.queue_startup(ids,2)
            self.assertEqual(len(s.warming),3)
            s.touch_viewer('v',dict(region='HaggaBasin',layers=[]))
            self.assertEqual(s.next_warm_job(),'haggaNative')
            for job,(pid,start) in list(s.warming.items()):
                s.state[job]=dict(pid=pid,startTime=start)
                s.finish_warm_job(job,3)
            s.queue_startup(ids,20)
            self.assertFalse(s.warming)
            ids['HaggaBasin']=(43,'200')
            s.queue_startup(ids,40)
            self.assertEqual(s.warming,{'haggaNative':(43,'200')})
            s.finish_warm_job('haggaNative',44)
            s.queue_startup(ids,45)
            self.assertFalse(s.warming)
            s.queue_startup(ids,80)
            self.assertEqual(s.next_warm_job(),'haggaNative')

    def test_warm_workers_serialize_without_viewers_and_go_idle(self):
        with tempfile.TemporaryDirectory() as folder:
            s=service(Path(folder)/'bundle',Path(folder)/'settings')
            s.PARALLEL_MAPS=True
            s.live_enabled=True
            ids={'DeepDesert':(10,'1'),'HaggaBasin':(11,'2')}
            s.queue_startup(ids,0)
            seen=[]
            def sample(name):
                seen.append((name,len(s.active_jobs)))
                pid,start=ids[s.map_jobs[name]]
                s.state[name]=dict(pid=pid,startTime=start)
                time.sleep(.1)
            threads=[threading.Thread(target=s.collection_worker,args=(job,lambda n=job:sample(n)),daemon=True)
                     for job in list(s.warming)]
            try:
                for t in threads:t.start()
                with s.control:self.assertTrue(s.control.wait_for(lambda:not s.warming,timeout=4))
                s.queue_startup(ids,60)
                self.assertFalse(s.warming)
                self.assertCountEqual(seen,[('native',1),('haggaNative',1)])
            finally:
                s.stop.set()
                with s.control:s.control.notify_all()
                for t in threads:t.join(1)


    def test_guest_discovery_tracks_viewers_without_losing_cached_regions(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            value.PARALLEL_MAPS=True
            value.live_enabled=True
            value.touch_viewer('first')
            self.assertEqual(value.watched_regions,{'DeepDesert'})
            value.state['native']={'cached':True}
            value.touch_viewer('first',{'region':'HaggaBasin','layers':[]})
            self.assertEqual(value.watched_regions,{'HaggaBasin'})
            with patch.object(value.atlas_runtime,'collect_pois') as read:
                value.collect_pois_once()
                read.assert_called_once_with(value.ROOT/'hagga',value.ROOT)
            value.touch_viewer('other',{'region':'DeepDesert','layers':[]})
            self.assertEqual(value.watched_regions,{'HaggaBasin','DeepDesert'})
            self.assertEqual(value.state['native'],{'cached':True})
            value.viewers.release('first')
            value.sync_viewer_demand()
            self.assertEqual(value.watched_regions,{'DeepDesert'})


    def test_selected_map_discovery_runs_before_other_map_on_return(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            value.live_enabled=True;value.state['live']=True
            value.touch_viewer('fixture',{'region':'HaggaBasin','layers':['worms']})
            starts=[];observed=threading.Event();workers=[]
            def observe(name):
                starts.append(name);observed.set()
            try:
                for name in ('native','haggaNative'):
                    worker=threading.Thread(target=value.collection_worker,args=(name,lambda n=name:observe(n)));worker.start();workers.append(worker)
                self.assertTrue(observed.wait(2))
                self.assertEqual(starts[0],'haggaNative')
            finally:
                value.stop.set()
                with value.control:value.control.notify_all()
                for worker in workers:worker.join(3)

    def test_returning_viewer_bypasses_prior_read_cooldown(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            value.live_enabled=True;value.state.update(live=True,refreshSeconds=60)
            first=threading.Event();resumed=threading.Event();calls=[]
            def observe():
                calls.append(1)
                (first if len(calls)==1 else resumed).set()
            value.touch_viewer('fixture',{'region':'HaggaBasin','layers':['worms']})
            self.assertEqual(value.waiting_jobs.get('haggaNative'),0)
            worker=threading.Thread(target=value.collection_worker,args=('haggaPositions',observe));worker.start()
            try:
                self.assertTrue(first.wait(2))
                with value.control:value.viewers.release('fixture')
                value.touch_viewer('fixture',{'region':'HaggaBasin','layers':['worms']})
                self.assertTrue(resumed.wait(2),'Re-entry waited for the prior 60-second period')
            finally:
                value.stop.set()
                with value.control:value.control.notify_all()
                worker.join(3)

    def test_settings_status_reports_inflight_work_without_starting_viewer_demand(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            value.state.update(live=False,refreshing=True,stopping=False,activity=['native'],refreshSeconds=3)
            request=types.SimpleNamespace(path='/collection-status?key='+value.KEY,server=types.SimpleNamespace(server_port=1234),
                headers={'Host':'127.0.0.1:1234'},wfile=io.BytesIO(),send_error=lambda *args: self.fail(str(args)),
                send_response=lambda *args: None,send_header=lambda *args: None,end_headers=lambda: None)
            with patch.object(value,'touch_viewer') as touch:
                value.Handler.do_GET(request)
                touch.assert_not_called()
            result=json.loads(request.wfile.getvalue())
            self.assertTrue(result['refreshing'])
            self.assertEqual(result['activity'],['native'])

    def test_live_waits_for_viewer_and_pauses_after_viewer_expires(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            value.job_period=lambda name:.01
            reads=[]; observed=threading.Event()
            def observe():
                reads.append(1)
                with value.control:value.viewers.release('legacy')
                observed.set()
            worker=threading.Thread(target=value.collection_worker,args=('db',observe))
            worker.start()
            try:
                self.assertFalse(observed.wait(.4))
                value.touch_viewer()
                self.assertTrue(observed.wait(2))
                time.sleep(.4)
                self.assertEqual(len(reads),1)
                self.assertTrue(value.live_enabled)
                observed.clear();value.touch_viewer()
                self.assertTrue(observed.wait(2))
                self.assertEqual(len(reads),2)
            finally:
                value.stop.set()
                with value.control:value.control.notify_all()
                worker.join(3)

    def test_viewer_release_keeps_peers_and_cancels_only_after_last_viewer(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            first='tablet-viewer-0001';second='desktop-viewer-0002'
            value.touch_viewer('local-host:'+first);value.touch_viewer('local-host:'+second)
            value.active_jobs.add('db')
            statuses=[]
            def release(viewer):
                request=types.SimpleNamespace(path='/viewer?key='+value.KEY,server=types.SimpleNamespace(server_port=1234),
                    headers={'Host':'127.0.0.1:1234','Content-Type':'application/json','Content-Length':'16','X-DST-Atlas-Viewer':viewer},
                    rfile=io.BytesIO(b'{"active":false}'),wfile=io.BytesIO(),send_error=lambda code,*args:statuses.append(code),
                    send_response=lambda code:statuses.append(code),send_header=lambda *args:None,end_headers=lambda:None)
                value.Handler.do_POST(request)
            with patch.object(value.atlas_process,'cancel_job') as cancel:
                release(first)
                self.assertEqual(statuses[-1],200);cancel.assert_not_called()
                release(second)
                self.assertEqual(statuses[-1],200);cancel.assert_called_once_with('db')
                self.assertTrue(value.live_enabled)
                value.touch_viewer(first)
                self.assertTrue(value.viewers.active())

    def test_live_defaults_on_without_changing_other_preferences(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertTrue(atlas_live.load(folder))
            prefs={'region':'HaggaBasin','layers':['worms'],'refreshSeconds':10}
            atlas_preferences.save(folder,prefs)
            atlas_live.save(folder,False)
            self.assertEqual(atlas_preferences.load(folder),prefs)
            atlas_preferences.save(folder,{**prefs,'region':'DeepDesert'})
            self.assertFalse(atlas_live.load(folder))

    def test_disabled_maps_survive_restart_and_reject_viewer_wakeups(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder); settings=root/'shared-settings'
            first=service(root/'first',settings)
            self.assertEqual(action(first,'/live/stop',{'mapsDisabled': True},'remote'),403)
            self.assertTrue(first.live_enabled)
            self.assertEqual(action(first,'/live/stop',{'mapsDisabled': True}),200)
            second=service(root/'second',settings)
            second.touch_viewer()
            self.assertFalse(second.viewers.active())
            self.assertFalse(second.live_enabled)
            self.assertEqual(action(second,'/live/start'),403)
            self.assertEqual(action(second,'/refresh'),403)
            self.assertEqual(action(second,'/live/start',{'mapsDisabled': False},'remote'),403)
            self.assertEqual(action(second,'/live/start',{'mapsDisabled': False}),200)
            self.assertTrue(service(root/'third',settings).live_enabled)

    def test_start_and_stop_survive_process_and_installer_bundle_changes(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder); settings=root/'shared-settings'
            first=service(root/'bundle-one',settings)
            self.assertTrue(first.live_enabled)
            self.assertEqual(action(first,'/live/stop'),200)
            second=service(root/'bundle-two',settings)
            self.assertFalse(second.live_enabled)
            self.assertFalse(second.state['live'])
            self.assertEqual(action(second,'/live/start'),200)
            second.live_enabled=False  # shutdown/recovery memory state must not clear intent
            third=service(root/'bundle-three',settings)
            self.assertTrue(third.live_enabled)
            self.assertTrue(third.state['live'])

    def test_failed_world_read_retries_without_disabling_live(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            value.job_period=lambda name:.01
            value.touch_viewer()
            attempts=[]; recovered=threading.Event()
            def observe():
                attempts.append(1)
                if len(attempts)==1: raise ValueError('World restarting')
                recovered.set()
            worker=threading.Thread(target=value.collection_worker,args=('db',observe))
            worker.start()
            try:
                self.assertTrue(recovered.wait(3))
                self.assertTrue(value.live_enabled)
                self.assertTrue(atlas_live.load(Path(folder)/'settings'))
            finally:
                value.stop.set()
                with value.control:value.control.notify_all()
                worker.join(3)

    def test_saved_stop_prevents_worker_reads_after_restart(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder); settings=root/'settings'
            atlas_live.save(settings,False)
            value=service(root/'bundle',settings)
            observed=threading.Event()
            worker=threading.Thread(target=value.collection_worker,args=('db',observed.set))
            worker.start()
            try:self.assertFalse(observed.wait(.4))
            finally:
                value.stop.set()
                with value.control:value.control.notify_all()
                worker.join(3)

    def test_unsaved_stop_is_reported_instead_of_claiming_it_will_survive_restart(self):
        with tempfile.TemporaryDirectory() as folder:
            value=service(Path(folder)/'bundle',Path(folder)/'settings')
            with patch.object(atlas_live,'save',side_effect=OSError('disk full')):
                self.assertEqual(action(value,'/live/stop'),500)
            self.assertTrue(value.live_enabled)

    def test_invalid_saved_values_cannot_disable_live(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'live-v1.json'
            for raw in ('invalid','null','{"enabled":0}','{"enabled":"false"}'):
                path.write_text(raw)
                self.assertTrue(atlas_live.load(folder))
