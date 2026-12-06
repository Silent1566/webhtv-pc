"""Opt-in single-owner build/run. All application output remains private."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import select
import tempfile
import subprocess
import sys
import time
from support import prepare,hashes,aggregate,exit_status

ROOT=Path(__file__).resolve().parents[4]
EVIDENCE=ROOT/'.superpowers/sdd/2026-12-06-real-media-performance'
PRIVATE=EVIDENCE/'private/probe'
APP=ROOT/'apps/desktop-flutter'
BINARY=APP/'build/linux/x64/profile/bundle/webhtv_pc'

def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()

def source_hashes():
    paths=[*APP.joinpath('lib').rglob('*.dart'),*Path(__file__).parent.glob('*.dart'),APP/'pubspec.lock',APP/'pubspec.yaml']
    return {str(p.relative_to(ROOT)):sha(p) for p in sorted(paths)}

GENERATED=[APP/'linux/flutter'/n for n in ['generated_plugin_registrant.cc','generated_plugin_registrant.h','generated_plugins.cmake']]

def stop(p):
    if p and p.poll() is None:
        os.killpg(p.pid,signal.SIGTERM)
        try:p.wait(timeout=8)
        except subprocess.TimeoutExpired:os.killpg(p.pid,signal.SIGKILL);p.wait()

def build():
    PRIVATE.mkdir(parents=True,exist_ok=True,mode=0o700)
    saved={p:p.read_bytes() for p in GENERATED}
    build_dir=PRIVATE/'builds'/str(time.time_ns())
    build_dir.mkdir(parents=True,mode=0o700)
    log=build_dir/'build.log'
    source=source_hashes()
    (build_dir/'source-hashes.json').write_text(json.dumps(source,indent=2))
    cache=os.environ.get('PUB_CACHE', str(Path.home()/'.pub-cache'))
    cmd='source .local/linux-build/environment.sh && export PUB_CACHE="$1" CMAKE_BUILD_PARALLEL_LEVEL=2 && cd apps/desktop-flutter && ../../.tools/flutter/bin/flutter build linux --profile --no-pub --target tool/real_media_perf/probe.dart'
    try:
        with log.open('w') as f:
            p=subprocess.run(['bash','-c',cmd,'--',cache],cwd=ROOT,stdout=f,stderr=subprocess.STDOUT,timeout=600)
        log.chmod(0o600)
        (build_dir/'build-command.json').write_text(json.dumps({'command':cmd,'returncode':p.returncode}))
        if p.returncode:raise RuntimeError('build failed; inspect private build log')
        if source!=source_hashes(): raise RuntimeError('build inputs changed')
        (PRIVATE/'current-build.json').write_text(json.dumps(dict(build=build_dir.name, binary_sha256=sha(BINARY),app_so_sha256=sha(BINARY.parent/'lib/libapp.so'),source_manifest_sha256=sha(build_dir/'source-hashes.json'))))
    finally:
        changed=[]
        for p,content in saved.items():
            if p.read_bytes()!=content:
                changed.append(str(p.relative_to(ROOT)));p.write_bytes(content)
        (build_dir/'generated-restoration.json').write_text(json.dumps({'restored':changed}))

def run(label):
    if not label.replace('-','').isalnum():raise ValueError('invalid label')
    dest=PRIVATE/label
    provenance=json.loads((PRIVATE/'current-build.json').read_text())
    if provenance['binary_sha256']!=sha(BINARY) or provenance['app_so_sha256']!=sha(BINARY.parent/'lib/libapp.so'):
        raise RuntimeError('profile bundle no longer matches probe build')
    source_manifest=PRIVATE/'builds'/provenance['build']/'source-hashes.json'
    if provenance['source_manifest_sha256']!=sha(source_manifest) or json.loads(source_manifest.read_text())!=source_hashes():
        raise RuntimeError('probe build source no longer matches')
    prepare(EVIDENCE/'private/snapshot',dest)
    (dest/'build-provenance.json').write_text(json.dumps(provenance,indent=2))
    env={k:v for k,v in os.environ.items() if k not in ['DISPLAY','WAYLAND_DISPLAY','DBUS_SESSION_BUS_ADDRESS','DBUS_STARTER_ADDRESS','DBUS_STARTER_BUS_TYPE','XAUTHORITY','ANDROID_HOME','ANDROID_SDK_ROOT','ADB_SERVER_SOCKET','FLUTTER_ENGINE_SWITCHES']}
    env.update({'HOME':str(dest/'home'),'XDG_CONFIG_HOME':str(dest/'config'),'XDG_DATA_HOME':str(dest/'data'),'XDG_CACHE_HOME':str(dest/'cache'),'XDG_STATE_HOME':str(dest/'state'),'XDG_RUNTIME_DIR':str(dest/'runtime'),'TMPDIR':str(dest/'tmp'),'PROBE_OPT_IN':'1','PROBE_OUTPUT':str(dest/'output'),'LIBGL_ALWAYS_SOFTWARE':'1','GDK_SCALE':'1','GDK_DPI_SCALE':'1','QT_SCALE_FACTOR':'1','NO_AT_BRIDGE':'1','PATH':'/usr/bin:/bin'})
    config=dest/'bus.conf'
    app=xvfb=bus=socket_dir=None
    logs=[]
    inventory={'label':label,'runtime_limit_seconds':600,'playback_attempt_limit_seconds':90,'renderer_requested':'software','viewport':[1280,800,24], 'resource_scope':'application PID only; child process metrics unavailable','resource_clock':'time.monotonic_ns; /proc stat starttime identity; single core=100%','interval_seconds':0.5}
    try:
        socket_dir=tempfile.TemporaryDirectory(prefix='webhtv-bus-', dir='/tmp')
        address='unix:path='+str(Path(socket_dir.name)/'bus')
        config.write_text('<busconfig><type>session</type><listen>'+address+'</listen><auth>EXTERNAL</auth><policy context="default"><allow own="*"/><allow send_destination="*"/><allow receive_sender="*"/></policy></busconfig>')
        env['DBUS_SESSION_BUS_ADDRESS']=address
        buslog=(dest/'bus.log').open('w');logs.append(buslog)
        bus=subprocess.Popen(['dbus-daemon','--nofork','--print-address=1','--config-file='+str(config)],env=env,stdout=subprocess.PIPE,stderr=buslog,start_new_session=True)
        logs.append(bus.stdout)
        ready,_,_=select.select([bus.stdout],[],[],10)
        if not ready:
            raise RuntimeError('D-Bus startup timed out; inspect private bus log')
        announced=os.read(bus.stdout.fileno(),4096).decode().strip()
        if bus.poll() is not None or announced.split(',',1)[0]!=address:
            raise RuntimeError('D-Bus startup failed; inspect private bus log')
        xvlog=(dest/'xvfb.log').open('w');logs.append(xvlog)
        readfd,writefd=os.pipe()
        xvfb=subprocess.Popen(['Xvfb','-displayfd',str(writefd),'-screen','0','1280x800x24','-nolisten','tcp','-noreset'],env=env,pass_fds=(writefd,),stdout=xvlog,stderr=xvlog,start_new_session=True)
        os.close(writefd)
        ready,_,_=select.select([readfd],[],[],10)
        if not ready:raise RuntimeError('Xvfb timeout')
        display=os.read(readfd,64).decode().strip();os.close(readfd)
        if not display.isdigit() or display=='0':raise RuntimeError('unsafe display')
        env['DISPLAY']=':'+display
        binary=BINARY
        inventory['binary_sha256']=hashlib.sha256(binary.read_bytes()).hexdigest()
        inventory['app_so_sha256']=hashlib.sha256((binary.parent/'lib/libapp.so').read_bytes()).hexdigest()
        runtime=(dest/'runtime.log').open('w');logs.append(runtime)
        app_env=env | {'LD_LIBRARY_PATH':str(ROOT/'.local/linux-build/sysroot/usr/lib/x86_64-linux-gnu')}
        app=subprocess.Popen([str(binary),'--enable-software-rendering'],cwd=binary.parent,env=app_env,stdout=runtime,stderr=runtime,start_new_session=True)
        inventory['pid']=app.pid
        renderer={}
        clock=os.sysconf('SC_CLK_TCK');page=os.sysconf('SC_PAGE_SIZE');start=time.monotonic();prev=None;samples=[]
        while app.poll() is None:
            if time.monotonic()-start>600:
                inventory['timeout']=True;stop(app);break
            try:
                fields=Path('/proc/'+str(app.pid)+'/stat').read_text().rsplit(')',1)[1].split()
                t=time.monotonic_ns();ticks=int(fields[11])+int(fields[12]);rss=int(fields[21])*page
                row={'monotonic_ns':t,'pid':app.pid,'start_ticks':int(fields[19]),'cpu_ticks':ticks,'rss_bytes':rss,'cpu_percent':None}
                if prev: row['cpu_percent']=(ticks-prev['cpu_ticks'])/clock/((t-prev['monotonic_ns'])/1e9)*100
                if prev and row['start_ticks']!=prev['start_ticks']: raise RuntimeError('application PID reused')
                samples.append(row);prev=row
                if not renderer.get('gallium_mapped') and len(samples)%4==0:
                    proc=Path('/proc')/str(app.pid)
                    maps=(proc/'maps').read_text(); env_data=(proc/'environ').read_bytes()
                    renderer=dict(gallium_mapped='libgallium' in maps,llvm_mapped='libLLVM' in maps,software_requested=b'LIBGL_ALWAYS_SOFTWARE=1' in env_data.split(bytes(1)),render_device_fd_count=sum('/dev/dri/' in str(fd.resolve()) for fd in (proc/'fd').iterdir()),sysroot_mapped=str(ROOT/'.local/linux-build/sysroot') in maps)
            except FileNotFoundError:pass
            time.sleep(.5)
        inventory['returncode']=app.returncode;inventory['elapsed_seconds']=time.monotonic()-start
        (dest/'resources.json').write_text(json.dumps(samples))
        renderer['impeller_gles_sdf']='Impeller rendering backend (OpenGLESSDF)' in (dest/'runtime.log').read_text(errors='replace')
        (dest/'renderer.json').write_text(json.dumps(renderer))
    finally:
        stop(app);stop(bus);stop(xvfb)
        if socket_dir is not None:socket_dir.cleanup()
        for f in logs:f.close()
        inventory['snapshot_unchanged']=json.loads((dest/'input-hashes.json').read_text())==hashes(EVIDENCE/'private/snapshot')
        (dest/'inventory.json').write_text(json.dumps(inventory,indent=2))
        for p in dest.rglob('*'):p.chmod(0o700 if p.is_dir() else 0o600)
    raw=dest/'output/raw.json'
    if raw.exists():
        result=aggregate(json.loads(raw.read_text()))
        (dest/'summary.json').write_text(json.dumps(result,indent=2));(dest/'summary.json').chmod(0o600)
    print(json.dumps({'run':label,'returncode':inventory.get('returncode'),'timeout':inventory.get('timeout',False),'snapshot_unchanged':inventory['snapshot_unchanged']}),flush=True)
    return exit_status(inventory)

if __name__=='__main__':
    os.umask(0o077)
    parser=argparse.ArgumentParser();parser.add_argument('--opt-in',action='store_true');parser.add_argument('--build',action='store_true');parser.add_argument('--run');args=parser.parse_args()
    if not args.opt_in:parser.error('--opt-in required')
    if args.build:build()
    if args.run:sys.exit(run(args.run))
